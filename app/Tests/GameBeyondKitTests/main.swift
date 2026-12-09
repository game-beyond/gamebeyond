import Foundation
import TestHarness

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "hold-lock" {
    holdLockForever(CommandLine.arguments[2])
}

var t = Harness()
testPlan(&t)
testFormats(&t)
testSystem(&t)
testTransaction(&t)
testPrefix(&t)
testPreflight(&t)
testEngineUpdate(&t)
testGameDetection(&t)
t.report()
