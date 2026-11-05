// node tests/plaintext.test.js — every Text item renders as plain text.
// Process names, mount points and sensor labels come from the system; a process
// named "<img src=…>" must show as text, never be parsed as rich text.
const fs = require("fs")
const path = require("path")
const assert = require("assert/strict")

for (const file of ["Panel.qml", "Sampler.qml"]) {
  const lines = fs.readFileSync(path.join(__dirname, "..", file), "utf8").split("\n")
  lines.forEach((line, i) => {
    if (!/(^|\s|: )Text \{\s*$/.test(line)) return
    assert.match(lines[i + 1] || "", /^\s*textFormat: Text\.PlainText\s*$/, `${file}:${i + 1} Text without PlainText`)
  })
}

console.log("plaintext tests passed")
