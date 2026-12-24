import Foundation
import Vision
import CoreML
import Metal
import CoreImage
import simd

typealias V = SIMD2<Float>
func clip(_ x: Float) -> Float { max(0,min(1,x)) }
func mix(_ a: V,_ b: V,_ t: Float) -> V { a+(b-a)*t }
func avg(_ p: [V]) -> V { p.reduce(.zero,+)/Float(p.count) }
func buffer(_ w:Int,_ h:Int) -> CVPixelBuffer {
    var result: CVPixelBuffer?
    let options = [kCVPixelBufferMetalCompatibilityKey:true,kCVPixelBufferIOSurfacePropertiesKey:[:] as NSDictionary] as CFDictionary
    precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,options,&result)==0)
    return result!
}

// Pixel coordinates in the mirrored image, with the origin at the top left.
struct Hand:Codable {
    var p: [V]
    var z: [Float]
    var wrist: V { p[0] }
    var palm: V { avg([p[0],p[5],p[9],p[13],p[17]]) }
    var width: Float { max(8,distance(p[5],p[17]),distance(p[0],p[9])*0.77) }
    var pinch: V { (p[4]+p[8])*0.5 }
    var gap: Float { distance(p[4],p[8])/width }
    var angle: Float { atan2(p[9].y-wrist.y,p[9].x-wrist.x) }
    var closed: Int {
        [8,12,16,20].filter { distance(p[$0],wrist)<distance(p[$0-2],wrist)*1.08 }.count
    }
    var rim: [V] { [p[4],p[12],p[20]] }
    func filtered(_ old: Hand?,dt:Float) -> Hand {
        guard let old, dt<0.14, distance(old.wrist,wrist)<width*1.7 else { return self }
        var result=self
        for i in p.indices {
            let delta=distance(p[i],old.p[i])/width
            let rate: Float=15+85*clip(delta*5)
            result.p[i]=mix(old.p[i],p[i],1-exp(-rate*dt))
        }
        return result
    }
}

struct Crop {
    let center, right, down: V
    let size: Float
    init?(_ pts:[V],_ axis:V,shift:V = .zero,scale:Float=1) {
        guard pts.count>=5,length(axis)>3 else { return nil }
        let d = -normalize(axis), r=V(d.y,-d.x)
        let x=pts.map{dot($0,r)},y=pts.map{dot($0,d)}
        let w=x.max()!-x.min()!,h=y.max()!-y.min()!
        size=max(w,h)*1.62*scale
        guard size>30 && size.isFinite else {return nil}
        center=r*((x.max()!+x.min()!)*0.5)+d*((y.max()!+y.min()!)*0.5-h*0.035)+shift
        right=r;down=d
    }
    func point(_ x:Float,_ y:Float)->V {
        center+(right*(x-112)+down*(y-112))*(size/224)
    }
}

// Use measured motion to place the next crop, never to synthesize a hand.
// Retain a lost region only long enough to span an occasional blurred frame.
struct SweepRegion {
    let hand:Hand
    let time:Double
    private(set) var velocity=V.zero
    var missed=false

    init(_ sample:Hand,_ t:Double,from old:SweepRegion?=nil) {
        hand=sample;time=t
        guard let old else {return}
        let dt=Float(t-old.time)
        guard dt>0,dt<=0.090 else {return}
        let delta=sample.palm-old.hand.palm
        let raw=delta/max(0.012,dt)
        let limit=36*min(sample.width,old.hand.width)
        let bounded=raw*min(1,limit/max(1,length(raw)))
        let gain:Float=dot(old.velocity,bounded)<0 ? 0.90:0.68
        velocity=mix(old.velocity,bounded,gain)
    }

    func shift(at t:Double)->V {
        let dt=Float(min(0.050,max(0,t-time)))
        let v=velocity*dt
        let fraction=length(v)/hand.width
        guard fraction>0.035 else {return .zero}
        let gain=clip((fraction-0.035)/0.14)*0.75
        return v*min(gain,1.15/fraction)
    }
    func crop(at t:Double)->Crop? {
        let offset=shift(at:t)
        let extra:Float=missed ? 0.08:0
        return Crop(hand.p,hand.p[9]-hand.wrist,shift:offset,scale:1+extra)
    }
}

// Vision reacquires lost hands. Core ML runs the original 21-point model
// on oriented, tightly cropped images between acquisitions.
final class Tracker {
    let model: MLModel
    let context: CIContext
    let tile=buffer(224,224)
    private var regions=[SweepRegion]()
    private var measured=[Hand]()
    var previous:[Hand] {
        get {measured}
        set {measured=newValue;regions=[]}
    }
    var count=0
    let request=VNDetectHumanHandPoseRequest()
    init(device:MTLDevice,url:URL) throws {
        let config=MLModelConfiguration()
        config.computeUnits = .all
        model=try MLModel(contentsOf:url,configuration:config)
        context=CIContext(mtlDevice:device,options:[.cacheIntermediates:false,.workingColorSpace:NSNull()])
        request.maximumHandCount=2
    }
    func infer(_ image:CIImage,_ crop:Crop) throws -> Hand? {
        let s=224/crop.size, u=crop.right*s,v=crop.down*s
        let origin=V(0,Float(image.extent.height))-crop.center
        let transform=CGAffineTransform(a:CGFloat(u.x),b:CGFloat(-v.x),c:CGFloat(-u.y),d:CGFloat(v.y),
                                        tx:CGFloat(112+dot(origin,u)),ty:CGFloat(112-dot(origin,v)))
        context.render(image.transformed(by:transform),to:tile,bounds:CGRect(x:0,y:0,width:224,height:224),colorSpace:nil)
        let input=try MLDictionaryFeatureProvider(dictionary:["image":MLFeatureValue(pixelBuffer:tile)])
        let out=try model.prediction(from:input)
        guard let score=out.featureValue(for:"presence")?.multiArrayValue,score[0].floatValue>0.46,
              let coords=out.featureValue(for:"points")?.multiArrayValue else {return nil}
        var p=[V](),z=[Float]()
        for j in stride(from:0,to:63,by:3) {
            let pt=crop.point(coords[j].floatValue,coords[j+1].floatValue)
            guard pt.x.isFinite && pt.y.isFinite else {return nil}
            p.append(pt);z.append(coords[j+2].floatValue*crop.size/224)
        }
        let hand=Hand(p:p,z:z)
        return hand.width > crop.size*0.063 ? hand:nil
    }
    func track(_ frame:CVPixelBuffer,duoTime:Double?=nil) throws -> [Hand] {
        let image=CIImage(cvPixelBuffer:frame).oriented(.upMirrored)
        count += 1
        var found=[Hand]()
        let time=duoTime.flatMap{$0.isFinite ? $0:nil}
        var updated=[SweepRegion]()
        var coast=[SweepRegion]()
        func distinct(_ hand:Hand,_ old:Hand)->Bool {
            let w=min(hand.width,old.width)
            if distance(hand.wrist,old.wrist)<w*0.62 {return false}
            return time==nil || distance(hand.palm,old.palm)>max(w*0.52,0.30*max(hand.width,old.width))
        }
        func add(_ crop:Crop?,from old:SweepRegion?=nil) throws {
            guard let crop,let hand=try infer(image,crop),
                  found.allSatisfy({distinct(hand,$0)}) else {return}
            if let time {
                if let old {
                    let scale=hand.width/old.hand.width
                    let center=old.hand.palm+old.shift(at:time)
                    guard (0.48...2.05).contains(scale),
                          distance(hand.palm,center)<old.hand.width*1.7 else {return}
                }
                updated.append(SweepRegion(hand,time,from:old))
            }
            found.append(hand)
        }
        if let time,!regions.isEmpty {
            for var region in regions where time>region.time && time-region.time<=0.090 {
                let n=found.count
                try add(region.crop(at:time),from:region)
                // Try the original crop only on a fast miss. Normal frames
                // continue to require just one prediction per visible palm.
                if found.count==n && !region.missed &&
                    length(region.shift(at:time))>region.hand.width*0.15 {
                    let h=region.hand
                    try add(Crop(h.p,h.p[9]-h.wrist),from:region)
                }
                if found.count==n {
                    region.missed=true
                    coast.append(region)
                }
            }
        } else {
            for h in measured {try add(Crop(h.p,h.p[9]-h.wrist))}
        }
        if found.isEmpty || (found.count<2 && count%3==0) {
            let handler=VNImageRequestHandler(cvPixelBuffer:frame,orientation:.upMirrored)
            try handler.perform([request])
            for observation in request.results ?? [] where found.count<2 {
                let joints=try observation.recognizedPoints(.all)
                func point(_ j:VNRecognizedPoint)->V {
                    V(Float(j.location.x*image.extent.width),Float((1-j.location.y)*image.extent.height))
                }
                guard let wrist=joints[.wrist],let middle=joints[.middleMCP] else {continue}
                let pts=joints.values.filter{$0.confidence>0.16}.map(point)
                try add(Crop(pts,point(middle)-point(wrist)))
            }
        }
        // Prefer fresh detections to coasting crops on the next frame.
        for region in coast where updated.count<2 && found.allSatisfy({distinct(region.hand,$0)}) {
            updated.append(region)
        }
        regions=updated
        measured=found
        return found
    }
}
