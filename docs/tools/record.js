// Personal export only. Do not add this file to the normal image/text share.
function installTransfer(button, getDraft, english) {
 button.hidden=false;
 const tr=(ja,en)=>english?en:ja;
 const panel=document.createElement('dialog');
 panel.id='moveRecord';
 panel.setAttribute('aria-labelledby','moveTitle');
 function add(tag,label) {
  const n=document.createElement(tag); n.textContent=label; panel.append(n); return n;
 }
 const close=add('button',tr('閉じる','Close'));
 close.onclick=()=>panel.close();
 const title=add('h2',tr('ねこのまどに残す','Save in Neko no Mado')); title.id='moveTitle';
 const note=add('p','');
 const send=add('button',tr('共有から「ねこのまど」を選ぶ','Choose Neko no Mado in Share'));
 const save=add('a',tr('引き継ぎファイルを保存','Save transfer file'));
 const how=add('p',tr('保存したファイルをiPhoneの「ファイル」で開くと、アプリで内容を確認できます。','Open the saved file in Files on your iPhone to review it in the app.'));
 const store=add('a',tr('アプリを入れる ↗','Get the iPhone app ↗'));
 store.href="https://apps.apple.com/jp/app/id6801962436"; store.rel='noopener noreferrer';store.target='_blank';
 const error=add('p','');error.setAttribute('role','alert');
 document.body.append(panel);
 let last='',id='',file=null,url='';
 function release(){
  if(url)URL.revokeObjectURL(url);
  save.removeAttribute('href');url='';file=null;
 }
 panel.addEventListener('close',release);
 send.onclick=async()=>{
  if(!file)return;
  const current=file;
  try{await navigator.share({files:[current]})}catch(e){
   if(file===current&&e.name!=='AbortError')error.textContent=tr('下のリンクからファイルを保存して開いてください。','Save and open the file instead.');
  }
 };
 button.onclick=()=>{
  const draft=getDraft();if(!draft)return;
  release();error.textContent='';send.hidden=save.hidden=how.hidden=store.hidden=true;
  panel.showModal();
  try{
   const {kind,name,day,fields,image}=draft;
   let jpeg;
   if(image){
    const canvas=document.createElement('canvas');
    const scale=Math.min(1,1600/Math.max(image.naturalWidth,image.naturalHeight));
    canvas.width=Math.max(1,Math.round(image.naturalWidth*scale));
    canvas.height=Math.max(1,Math.round(image.naturalHeight*scale));
    const ctx=canvas.getContext('2d');ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);
    ctx.drawImage(image,0,0,canvas.width,canvas.height);
    jpeg=canvas.toDataURL('image/jpeg',.88).split(',')[1];
    canvas.width=canvas.height=1;
    if(!jpeg||jpeg.length>4000000)throw Error('image');
   }
   const clean=Object.fromEntries(Object.entries(fields).filter(([,v])=>Boolean(v)));
   const signature=JSON.stringify([kind,name,day,clean,image?.src]);
   if(last!==signature){id=crypto.randomUUID();last=signature}
   const record={format:'jp.nekowidget.web-record',version:1,id,kind,name,day,fields:clean,jpeg};
   file=new File([JSON.stringify(record)],'cat-'+day+'-'+id.slice(0,6)+'.nekomado',{type:'application/octet-stream'});
   if(file.size>4194304)throw Error('size');
   url=URL.createObjectURL(file);
   save.href=url;save.download=file.name;
   try{send.hidden=!navigator.share||!navigator.canShare?.({files:[file]})}catch{send.hidden=true}
   note.textContent=tr('入力内容'+(jpeg?'と写真':'')+'が入った自分用のファイルです。','This file contains your entries'+(jpeg?' and photo':'')+'. Keep it private.');
   save.hidden=how.hidden=store.hidden=false;
  }catch{
   release();note.textContent=tr('引き継ぎファイルを作れませんでした。入力内容はそのままです。','Could not create the file. Your entries are still here.');
  }
 };
}
