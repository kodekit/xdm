#!/usr/bin/env node
// What Phantom.swift gives to yt-dlp, run by Node instead of JavaScriptCore, for machines without macOS.
// Called `phantomjs` and put into the PATH, the real yt-dlp uses it:  ln -s …/Tests/phantom.js somewhere/phantomjs
const fs = require('fs'), path = require('path'), vm = require('vm');
if (process.argv.includes('-v')) { console.log('2.1.1'); process.exit(0); }
const swift = fs.readFileSync(path.join(path.dirname(fs.realpathSync(__filename)), '../Sources/xdm-js/Phantom.swift'), 'utf8');
const part = name => new RegExp(`static let ${name} = #"""\\n([\\s\\S]*?)\\n    """#`).exec(swift)[1];
const context = vm.createContext({ console });
let page;
const host = {
  read: file => fs.readFileSync(file, 'utf8'), write: (file, text) => fs.writeFileSync(file, text), exit: code => process.exit(code),
  sleep: ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms),
  page: (source, isNew) => { if (isNew) page = vm.createContext({}); return vm.runInContext(isNew ? part('inside') + source : source, page); },
};
const runTimers = vm.runInContext(part('outside'), context)(host);
vm.runInContext(fs.readFileSync(process.argv.findLast(a => !a.startsWith('-')), 'utf8'), context);
runTimers();
