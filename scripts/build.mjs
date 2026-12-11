import {execFileSync,spawnSync} from 'node:child_process';
import {mkdirSync,copyFileSync,readdirSync,readFileSync,writeFileSync} from 'node:fs';
import {homedir} from 'node:os';
import {dirname,resolve} from 'node:path';
const root=resolve(import.meta.dirname,'..');
const moon=process.platform==='win32'?'moon.exe':'moon';
const {items}=JSON.parse(execFileSync(moon,['version','--all','--json'],{cwd:root,encoding:'utf8'}));
const compiler=items.find(item=>item.name==='moonc');
if(!compiler?.path)throw new Error('MoonBit did not report the active compiler path.');
const compilerPath=compiler.path.replace(/^~(?=[\\/])/,homedir());
const moonHome=process.env.MOON_HOME||resolve(dirname(compilerPath),'..');
const core=resolve(root,moonHome,'lib/core');
const coreManifest=readFileSync(resolve(core,'moon.mod'),'utf8');
const coreVersion=coreManifest.match(/^version\s*=\s*"([^"]+)"/m)?.[1];
const coreLicense=coreManifest.match(/^license\s*=\s*"([^"]+)"/m)?.[1];
if(!coreVersion||!coreLicense)throw new Error('The active MoonBit core manifest must identify its version and license.');
const licenseFiles={
  'RootCover-LICENSE.txt':readFileSync(resolve(root,'LICENSE')),
  'THIRD_PARTY_NOTICES.md':readFileSync(resolve(root,'THIRD_PARTY_NOTICES.md')),
  'MoonBit-core-LICENSE.txt':readFileSync(resolve(core,'LICENSE')),
  'MoonBit-core-NOTICE.txt':readFileSync(resolve(core,'NOTICE')),
};
const sources={
  rootcover:{repository:'https://github.com/LMK-ai-nb/RootCover',license:'MIT'},
  moonbit_core:{repository:'https://github.com/moonbitlang/core',version:coreVersion,license:coreLicense},
  moonc:compiler.version,
};

const result=spawnSync(moon,['build','bridge','--target','js','--release','--deny-warn'],{cwd:root,stdio:'inherit'});
if(result.error||result.status!==0)process.exit(2);
for(const dir of ['dist','web/data','web/licenses','dist/licenses'])mkdirSync(resolve(root,dir),{recursive:true});
const bridge=readFileSync(resolve(root,'_build/js/release/build/bridge/bridge.js'),'utf8').replace(/\r\n/g,'\n');
for(const file of ['dist/engine.js','web/engine.js'])writeFileSync(resolve(root,file),bridge);
for(const name of readdirSync(resolve(root,'examples')).filter(x=>x.endsWith('.json')))copyFileSync(resolve(root,'examples',name),resolve(root,'web/data',name));
for(const folder of ['web/licenses','dist/licenses']){
  for(const [name,content] of Object.entries(licenseFiles))writeFileSync(resolve(root,folder,name),content);
  writeFileSync(resolve(root,folder,'sources.json'),JSON.stringify(sources,null,2)+'\n');
}
console.log('Built shared MoonBit nonlinear interval solver.');
