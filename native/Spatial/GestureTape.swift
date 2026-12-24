import Foundation
import simd

// A take stores solver inputs, never a CVPixelBuffer, rendered mesh or RGB packet.
struct GestureInput {
    struct Points:Codable {
        let time:Double,hands:[Hand],shoulder:ShoulderFrame?
        func validate()throws {
            func plausible(_ v:V)->Bool {abs(v.x)<65536 && abs(v.y)<65536}
            guard time.isFinite,(0...15).contains(time),hands.count<=2,
                  hands.allSatisfy({ $0.p.count==21 && $0.z.count==21 &&
                      $0.p.allSatisfy(plausible) && $0.z.allSatisfy{abs($0)<65536} }) else {throw TapeError.invalid}
            if let s=shoulder {
                guard plausible(s.center),plausible(s.axis),s.span>=0,s.span<65536 else{throw TapeError.invalid}
            }
        }
    }
    let points:Points,depth:Data
}

enum TapeError:LocalizedError {
    case invalid
    var errorDescription:String? {"Invalid or unsupported HardLight take."}
}

struct GestureTape {
    struct Header:Codable {
        let mode:String,width:Int,height:Int
        let rapid:Bool,occlude:Bool,swapped:Bool,arc:Float,size:Int
    }
    let header:Header
    var mode:Mode {Mode(rawValue:header.mode)!}
    private(set) var frames=[GestureInput]()
    private var origin:Double?
    var duration:Double {frames.last?.points.time ?? 0}
    var capacity:Int {mode.usesLiDAR ? 900:1800}
    init(_ options:SpatialOptions,_ width:Int,_ height:Int) {
        header=Header(mode:options.mode.rawValue,width:width,height:height,
                      rapid:options.rapid,occlude:options.occlude,swapped:options.swapped,
                      arc:options.arc,size:options.size)
    }
    // Return false when the bounded take is complete. A real copy is
    // important here: a Data slice would retain the whole camera packet.
    mutating func append(_ time:Double,_ hands:[Hand],_ shoulder:ShoulderFrame?,_ packet:Data)->Bool {
        guard time.isFinite,frames.count<capacity else{return false}
        if origin==nil {origin=time}
        let relative=time-origin!
        if relative>15 {return false}
        if !frames.isEmpty && relative<=duration {return true}
        let points=GestureInput.Points(time:relative,hands:hands,shoulder:shoulder)
        guard (try? points.validate()) != nil else{return false}
        var depth=Data()
        if mode.usesLiDAR {
            guard packet.count==SpatialDecoder.bytes else{return false}
            depth=packet.subdata(in:(packet.endIndex-SpatialDecoder.depthBytes)..<packet.endIndex)
        }
        frames.append(GestureInput(points:points,depth:depth))
        return frames.count<capacity && duration<15
    }

    // Versioned, length-prefixed JSON metadata and fixed-size binary optical
    // samples. Store relative capture times only. Explicit Save is the only writer.
    private static let magic=Data("HLTAKE01".utf8)
    private init(header:Header){self.header=header}
    func save(_ url:URL)throws {
        guard frames.count>=2 else{throw TapeError.invalid}
        var result=Self.magic
        result.reserveCapacity(4096+frames.count*(2048+frames[0].depth.count))
        let encoder=JSONEncoder()
        func block<T:Encodable>(_ value:T)throws {
            let bytes=try encoder.encode(value)
            withUnsafeBytes(of:UInt32(bytes.count).littleEndian){result.append(contentsOf:$0)}
            result.append(bytes)
        }
        try block(header)
        try block(frames.count)
        for frame in frames {try block(frame.points);result.append(frame.depth)}
        try result.write(to:url,options:.atomic)
    }
    static func load(_ url:URL)throws->GestureTape {
        let file=try FileHandle(forReadingFrom:url)
        defer {try? file.close()}
        guard try file.seekToEnd()<=250_000_000 else{throw TapeError.invalid}
        try file.seek(toOffset:0)
        func read(_ n:Int)throws->Data {
            guard let bytes=try file.read(upToCount:n),bytes.count==n else{throw TapeError.invalid}
            return bytes
        }
        func block<T:Decodable>(_ type:T.Type)throws->T {
            let size=try read(4).withUnsafeBytes{Int(UInt32(littleEndian:$0.loadUnaligned(as:UInt32.self)))}
            guard (1...16384).contains(size) else{throw TapeError.invalid}
            return try JSONDecoder().decode(type,from:read(size))
        }
        guard try read(magic.count)==magic else{throw TapeError.invalid}
        let h=try block(Header.self)
        guard let mode=Mode(rawValue:h.mode),(80...150).contains(h.size),(0...2.5).contains(h.arc),
              (1...16384).contains(h.width),(1...16384).contains(h.height),
              !mode.usesLiDAR || (h.width==1920 && h.height==1440) else{throw TapeError.invalid}
        var take=GestureTape(header:h)
        let n=try block(Int.self)
        guard (2...take.capacity).contains(n) else{throw TapeError.invalid}
        for i in 0..<n {
            let points=try block(GestureInput.Points.self)
            try points.validate()
            guard i==0 ? points.time==0:points.time>take.duration else{throw TapeError.invalid}
            let data=mode.usesLiDAR ? try read(SpatialDecoder.depthBytes):Data()
            if mode.usesLiDAR {
                let raw=data.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:256*192*4,as:SIMD4<Float>.self)}
                guard MetricK(raw) != nil else{throw TapeError.invalid}
            }
            take.frames.append(GestureInput(points:points,depth:data))
        }
        guard (try file.read(upToCount:1))?.isEmpty != false else{throw TapeError.invalid}
        return take
    }
}

// Re-create every state machine on restart. Wall-clock slow motion never
// changes the time deltas consumed by the filters or gesture classifiers.
actor ReplaySolver {
    private let spatial:SpatialSolver
    private var rgb:Gesture
    init(_ options:SpatialOptions) {
        spatial=SpatialSolver(options)
        rgb=Gesture(swap:options.swapped,mode:options.mode)
    }
    func step(_ input:GestureInput,_ size:V,_ options:SpatialOptions)throws->SpatialFrame {
        let p=input.points,t=p.time+100
        var output:SpatialFrame
        if options.mode.usesLiDAR {
            output=try spatial.solve(input.depth,t,p.hands,nil,options,p.shoulder)
        } else {
            rgb.update(p.hands,t,replayShoulder:p.shoulder,replaySize:size)
            let scene=Scene(faces:rgb.snow.art.thread,ice:rgb.snow.art.ice)
            output=SpatialFrame(scene:scene,packet:Data(),shield:nil,z:0,controls:[],pose:"",
                                stage:0,hands:p.hands.count,masked:false,snowPhase:rgb.snow.phase,lost:rgb.lost)
        }
        output.scene.replaySize=size
        output.scene.replayHands=p.hands
        return output
    }
}
