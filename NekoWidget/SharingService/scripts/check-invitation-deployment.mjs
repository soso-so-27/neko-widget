import {requireSingleHtmlCsp} from './public-policy-site-check-lib.mjs';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';import {join} from 'node:path';
import {preparePublicDocuments,invitationPaths,windowPaths,policyPaths,englishPaths,policyFile} from './invitation-assets.mjs';
import {checkGithubPagesRedirects} from './github-pages-redirect-check.mjs';
const root=await mkdtemp(join(tmpdir(),'neko-invitation-compare-'));
try{
 const output=join(root,'assets');await preparePublicDocuments(output);
 for(const path of [...invitationPaths,...windowPaths,'/.well-known/apple-app-site-association']){
  const expected=await readFile(join(output,path.slice(1)),'utf8');
  const response=await fetch('https://nekonomado.com'+path,{redirect:'manual',signal:AbortSignal.timeout(15000),headers:{'User-Agent':'neko-invitation-check/1.0'}});
  if(invitationPaths.includes(path)||windowPaths.includes(path))requireSingleHtmlCsp(response,path);
  if(response.status!==200||await response.text()!==expected)throw Error('Published invitation differs from docs: '+path+'; deploy the generated assets (do not change AASA).');
  console.log('MATCH',path);
 }
 for(const path of [...policyPaths, ...englishPaths]){
  const expected=await readFile(join(output,policyFile(path)),'utf8');
  for(const url of ['https://nekonomado.com'+path]){
   const response=await fetch(url,{signal:AbortSignal.timeout(15000)});
   requireSingleHtmlCsp(response,path);
   if(response.status!==200||(await response.text()).replace(/\r\n/g,'\n')!==expected)throw Error('Published policy differs from docs: '+url);
  }
  if(path!=='/'){
   const response=await fetch('https://nekonomado.com'+path.slice(0,-1),{signal:AbortSignal.timeout(15000)});
   requireSingleHtmlCsp(response,path.slice(0,-1));
   if(response.status!==200||await response.text()!==expected||new URL(response.url).pathname!==path)throw Error('Slashless policy route differs: '+path);
  }
  console.log('MATCH official policy',path);
 }
 const css=await fetch('https://nekonomado.com/assets/site.css');
 if(css.status!==200||await css.text()!==await readFile(join(output,'assets/site.css'),'utf8'))throw Error('Policy CSS differs');
 const enCss=await fetch('https://nekonomado.com/assets/en.css',{redirect:'manual',signal:AbortSignal.timeout(15000)});
 if(enCss.status!==200||await enCss.text()!==await readFile(join(output,'assets/en.css'),'utf8'))throw Error('English CSS differs');
 await checkGithubPagesRedirects();
}finally{await rm(root,{recursive:true,force:true});}
