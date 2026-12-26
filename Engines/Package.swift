// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "Engines", platforms:[.iOS(.v16)],products:[
.library(name:"WhisperKit",targets:["WhisperKit"]),
.library(name:"SpeakerKit",targets:["SpeakerKit"]),
.library(name:"LLM",targets:["llama"])
],targets:[
.target(name:"ArgmaxCore"),
.target(name:"WhisperKit",dependencies:["ArgmaxCore"]),
.target(name:"SpeakerKit",dependencies:["ArgmaxCore","WhisperKit"]),
.binaryTarget(name:"llama",url:"https://github.com/ggml-org/llama.cpp/releases/download/b6500/llama-b6500-xcframework.zip",checksum:"00e8636fdb02a2cbfec5612d8835b1cc33a1a23242195db331933ce7d4514975")
])
