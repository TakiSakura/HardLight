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
struct Hand {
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
    init?(_ pts:[V],_ axis:V) {
        guard pts.count>=5,length(axis)>3 else { return nil }
        let d = -normalize(axis), r=V(d.y,-d.x)
        let x=pts.map{dot($0,r)},y=pts.map{dot($0,d)}
        let w=x.max()!-x.min()!,h=y.max()!-y.min()!
        size=max(w,h)*1.62
        guard size>30 && size.isFinite else {return nil}
        center=r*((x.max()!+x.min()!)*0.5)+d*((y.max()!+y.min()!)*0.5-h*0.035)
        right=r;down=d
    }
    func point(_ x:Float,_ y:Float)->V {
        center+(right*(x-112)+down*(y-112))*(size/224)
    }
}

// Vision reacquires lost hands. Core ML runs the original 21-point model
// on oriented, tightly cropped images between acquisitions.
final class Tracker {
    let model: MLModel
    let context: CIContext
    let tile=buffer(224,224)
    var previous=[Hand]()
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
    func track(_ frame:CVPixelBuffer) throws -> [Hand] {
        let image=CIImage(cvPixelBuffer:frame).oriented(.upMirrored)
        count += 1
        var found=[Hand]()
        func add(_ crop:Crop?) throws {
            guard let crop, let hand=try infer(image,crop) else {return}
            if !found.contains(where:{distance($0.wrist,hand.wrist)<min($0.width,hand.width)*0.62}) { found.append(hand) }
        }
        for h in previous {try add(Crop(h.p,h.p[9]-h.wrist))}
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
        previous=found
        return found
    }
}
