// swift-tools-version: 6.0
import PackageDescription
let package = Package(name:"Core", platforms:[.iOS(.v18),.macOS(.v15)],products:[
.library(name:"Core",targets:["Domain","Storage","ChatBridge"])],targets:[
.target(name:"Domain"),.target(name:"ChatBridge",dependencies:["Domain"]),.systemLibrary(name:"CSQLite"),
.target(name:"Storage",dependencies:["Domain","CSQLite"]),
.testTarget(name:"CoreTests",dependencies:["Storage","Domain","ChatBridge"])])
