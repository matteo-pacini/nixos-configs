// Prints the own property names of JavaScript's built-in objects as this
// Qt's engine (V4) has them, one "V4BUILTINS <json>" line; builtins.js
// compares them with node's. Run by run.sh through qmltestrunner.
import QtQuick
import QtTest

TestCase {
    name: "builtins"

    function test_names() {
        const out = {};
        for (const [name, o] of [["Array", Array], ["String", String], ["Number", Number], ["Object", Object], ["Promise", Promise], ["Math", Math], ["JSON", JSON]]) {
            out[name] = Object.getOwnPropertyNames(o);
            if (o.prototype)
                out[name + ".prototype"] = Object.getOwnPropertyNames(o.prototype);
        }
        console.warn("V4BUILTINS " + JSON.stringify(out));
    }
}
