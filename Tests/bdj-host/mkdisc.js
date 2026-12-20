// #984: writes the synthetic BD-J disc (the dobby repo's linux/shell/test/fixtures/bd-menu-fixture.js, bdjDisc) as a
// BDMV folder. Usage: node mkdisc.js <bd-menu-fixture.js> <xlet.jar> <out dir>
'use strict';
const fs = require('fs');
const path = require('path');
const [fixture, jar, out] = process.argv.slice(2);
const { bdjDisc } = require(path.resolve(fixture));
const files = bdjDisc(fs.readFileSync(jar), 'DobbyTestXlet');
for (const [rel, data] of Object.entries(files)) {
  const p = path.join(out, rel);
  fs.mkdirSync(path.dirname(p), { recursive: true });
  fs.writeFileSync(p, data);
}
console.log(`mkdisc: ${Object.keys(files).length} files in ${out}`);
