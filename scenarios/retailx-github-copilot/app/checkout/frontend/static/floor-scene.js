"use strict";
const $=id=>document.getElementById(id);
const project=(x,y,z=0)=>[190+.94*x-.59*y,88+.31*x+.53*y-z];
const pts=(...points)=>points.map(p=>project(...p).join(',')).join(' ');
const poly=(c,...p)=>`<polygon points="${pts(...p)}" fill="${c}"/>`;
function box(x,y,z,w,d,h,top,front,side){
  return poly(side,[x+w,y,z],[x+w,y+d,z],[x+w,y+d,z+h],[x+w,y,z+h])+poly(front,[x,y+d,z],[x+w,y+d,z],[x+w,y+d,z+h],[x,y+d,z+h])+poly(top,[x,y,z+h],[x+w,y,z+h],[x+w,y+d,z+h],[x,y+d,z+h]);
}
const tile=(x,y,w,d,c,z=0)=>poly(c,[x,y,z],[x+w,y,z],[x+w,y+d,z],[x,y+d,z]);
function lettering(x,y,z,text,size,color,floor=false){
  const [a,b]=project(x,y,z);
  return `<g transform="matrix(.94 .31 ${floor?'-.59 .53':'0 1'} ${a} ${b})" fill="${color}" font-family="system-ui" font-weight="800" font-size="${size}" letter-spacing="1"><text>${text}</text></g>`;
}
function graphics(id){
  const nl=id==='NL',accent=nl?'#cd6147':'#398989',deep=nl?'#873d32':'#28636c',pale=nl?'#f6ba97':'#96c9b9',cream='#fff0ce';
  let scene=box(0,0,-13,478,280,13,'#ddceac','#c3a77f','#997f69');
  for(let x=0;x<478;x+=24)for(let y=0;y<280;y+=24)scene+=tile(x+.7,y+.7,Math.min(23,477-x),Math.min(23,279-y),(x+y)%48?'#f1e4c9':'#eadbc0');
  scene+=box(0,0,0,478,5,72,pale,cream,deep)+box(0,0,66,478,6,6,pale,accent,deep);
  scene+=box(0,6,0,5,126,60,pale,'#cfbca0','#e3cda9');
  scene+=lettering(176,7,46,nl?'UTRECHT MARKTHAL':'ANTWERPEN MARKT',19,deep);
  // The striped canopy and loose produce share a counter but have different heights.
  scene+=box(18,30,0,139,36,23,'#b67d50','#bd8454','#936541');
  for(let j=0;j<3;j++)for(let i=0;i<13;i++){
    const [cx,cy]=project(26+i*10,36+j*10,25);scene+=`<ellipse cx="${cx}" cy="${cy}" rx="4.8" ry="3.8" fill="${['#e28934','#c54c36','#92aa48'][Math.floor(i/5)]}"/><circle cx="${cx-1}" cy="${cy-1.6}" r="1.2" fill="#ffef93"/>`;
  }
  for(const x of [19,151])scene+=box(x,31,23,3,3,30,cream,'#947754','#80664e');
  for(let i=0;i<12;i++){const c=i%2?cream:accent,x=16+i*12;scene+=poly(c,[x,19,61],[x+12,19,61],[x+12,62,52],[x,62,52])+poly(c,[x,62,52],[x+12,62,52],[x+12,62,46],[x,62,46]);}
  const packs=['#c95b45','#ebad46','#74a58e','#e9dcb6','#7596b4'];
  for(let k=0;k<3;k++){
    const x=184+k*88;scene+=box(x,15,0,79,6,41,'#8e775e','#685d52','#493f37');
    for(let j=0;j<2;j++){scene+=box(x,16,2+j*18,79,22,3,'#e1bd86','#bd915e','#98734f');
      for(let i=0;i<8;i++){const a=x+4+i*9,z=5+j*18;scene+=box(a,24,z,7,9,10+(i%3),cream,packs[(i+j+k)%5],'#92795f')+poly(cream,[a+1,33,z+4],[a+6,33,z+4],[a+6,33,z+6],[a+1,33,z+6]);}}
    scene+=box(x,14,40,79,14,3,cream,'#d7c3a0','#a88f70');
  }
  scene+=tile(45,133,206,78,'#d7c5a5')+tile(48,136,200,72,'#e6d5b9')+lettering(58,226,0,'WACHTRIJ',11,'#81765f',true);
  for(const [x,y,direction] of [[170,202,1],[124,172,-1],[173,142,1]]){
    scene+=poly('#a28a69',[x-5*direction,y-4],[x+5*direction,y],[x-5*direction,y+4]);
  }
  for(let x=0;x<5;x++)scene+=poly('#8a9e85',[418+x*9,184],[423+x*9,188],[418+x*9,192]);
  // The entrance planter sits on the near corner, clear of the walking route.
  for(let i=0;i<3;i++){const x=20+i*19;scene+=box(x,247,0,17,17,14,'#daa988','#ad7358','#8e5c4d');const [a,b]=project(x+8,255,16);scene+=`<g transform="translate(${a} ${b})" fill="#638063"><path d="M0 2q-15 -1 -14 -17Q-1 -14 0 2" /><path fill="#799972" d="M0 1q-7 -16 2 -25Q11 -11 0 1"/><path fill="#476e61" d="M1 2q0 -16 14 -16Q15 0 1 2"/></g>`;}
  const kiosks=[112,186,251].map((y,i)=>{
    const x=332,[a,b]=project(x+9,y+8,44);
    return `<g data-fixture data-depth="${.31*x+.53*y}">`+tile(x+4,y-8,43,26,'#c7bca6')+box(x,y-12,0,31,23,25,'#f1ead9','#c8c8bc','#a9aaa2')+box(x-3,y-15,25,40,29,4,'#fffae7','#d6d3bf','#a6ae9f')+tile(x+17,y-5,13,12,'#405154',29)+box(x+7,y-4,29,4,5,10,'#b7b9ac','#727e7a','#576762')+box(x+1,y-3,36,23,4,14,'#64726d','#283e42','#506561')+poly('#75c8bb',[x+3,y+1,38],[x+22,y+1,38],[x+22,y+1,48],[x+3,y+1,48])+box(x+29,y-11,29,2.7,3,28,cream,'#989c90','#7e897c')+`<g transform="translate(${project(x+30,y-10,58)})"><rect data-light x="-3.6" y="-6" width="7.2" height="9.5" rx="2"/></g>`+lettering(x+3,y+11,8,'0'+(i+1),10,'#445954')+`</g>`;
  }).join('');
  const rails=[[58,127,240],[93,157,240],[58,187,204],[58,217,240]].map(([start,y,end])=>{
    let rail=poly('#667b79',[start,y,13],[end,y,13],[end,y,16],[start,y,16]);
    for(let x=start;x<=end;x+= (end-start)/4){
      rail+=box(x-1,y-1,0,2,2,19,'#e1e2cf','#7e9290','#506663');
    }
    return `<g data-fixture data-rail data-depth="${.31*((start+end)/2)+.53*y}">${rail}</g>`;
  }).join('');
  const timers=lanes.map(y=>`<text data-timer x="${project(315,y)[0]}" y="${project(315,y,39)[1]}" text-anchor="middle"></text>`).join('');
  return `<svg class="map" viewBox="0 0 655 408" role="img" aria-label="${nl?'Utrecht':'Antwerp'} miniature market, railed FIFO queue with alternating end openings and three working self-checkouts"><ellipse cx="339" cy="287" rx="267" ry="52" transform="rotate(15 339 287)" fill="#142334" opacity=".43"/>${scene}<g data-world>${kiosks}${rails}</g>${timers}</svg>`;
}
const lanes=[112,186,251];
const infos=[['NL','Utrecht','NL-401'],['BE','Antwerp','BE-102']];
$('stores').innerHTML=infos.map(([id,city,code])=>`<article id="${id}"><div><div><small>${id==='NL'?'Netherlands':'Belgium'} &middot; ${code}</small><h2>${city}</h2></div><span class="status">Fast route</span></div>${graphics(id)}
  <div class="metrics">
    <div><strong data-wait>0</strong><small>Shoppers waiting</small></div>
    <div><strong data-queue-average>&mdash;</strong><small>Avg queue wait</small></div>
    <div><strong data-last>&mdash;</strong><small>Last checkout</small></div>
    <div><strong data-average>&mdash;</strong><small>Avg checkout</small></div>
    <div><strong data-overflow>0</strong><small>Not admitted (full)</small></div>
  </div></article>`).join('');
const colors=['#26756c','#b78239','#587ba5','#a05d57','#7e6a99'],ns='http://www.w3.org/2000/svg';
let serial=0;
const reducedMotion=matchMedia('(prefers-reduced-motion: reduce)');
function person(s){
  const node=document.createElementNS(ns,'g'),n=serial++%colors.length;
  const skin=['#d9a580','#946546','#f1c39b'][n%3],hair=['#483b34','#523c32','#a37446'][n%3];
  node.dataset.actor='';
  node.innerHTML=`<ellipse cx="3" cy="1" rx="10" ry="3.8" fill="#766d5e" opacity=".3"/><g data-figure><path d="M-3 -10l-1 9m7 -9 1 9" fill="none" stroke="#384753" stroke-width="4"/><path d="M-6 0h4m4 0h4" stroke="#433f3c" stroke-width="2.8"/><path d="M-6 -19q6 -5 12 0l1 11q-7 3 -14 -1z" fill="${colors[n]}"/><path d="M-5 -18l-3 7m13 -6 3 6" fill="none" stroke="${skin}" stroke-width="3"/><path d="M6 -10q1 -6 4 -1" fill="none" stroke="#987d55"/><path d="M4 -10l9 1-1 8-8 -2z" fill="#d8b27f"/><circle cy="-23" r="5" fill="${skin}"/><path d="M-5 -22q-2 -9 6 -7 4 0 4 5l-7 -1 -1 4z" fill="${hair}"/></g>`;
  s.group.append(node);return {node,x:13,y:202};
}
function move(p,x,y,dt){
  const dx=x-p.x,dy=y-p.y,d=Math.hypot(dx,dy),k=d&&!reducedMotion.matches?Math.min(1,dt*240/d):1;
  p.x+=dx*k;p.y+=dy*k;p.node.dataset.depth=.31*p.x+.53*p.y;p.node.setAttribute('transform',`translate(${project(p.x,p.y)})`);
  p.node.lastElementChild.setAttribute('transform',`translate(0 ${k<1?-Math.abs(Math.sin(clock*10+p.y*.03))*1.6:0})`);return k===1;
}
