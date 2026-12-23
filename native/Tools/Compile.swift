import Foundation
import CoreML
let input=URL(fileURLWithPath:CommandLine.arguments[1])
let path=try MLModel.compileModel(at:input)
try FileManager.default.copyItem(at:path,to:URL(fileURLWithPath:CommandLine.arguments[2]))
