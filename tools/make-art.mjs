// Redraws site/art from the drawings in the code. Usage: node tools/make-art.mjs (needs Playwright and ImageMagick)
import fs from 'fs';import path from 'path';import {createRequire} from 'module';import {execSync} from 'child_process';
let pw;try{pw=createRequire(import.meta.url)('playwright')}catch{pw=createRequire(execSync('npm root -g').toString().trim()+'/')('playwright')}
const root=path.join(path.dirname(new URL(import.meta.url).pathname),'..');const html=fs.readFileSync(root+'/site/index.html','utf8');
const i=html.lastIndexOf('boot();');const page=html.slice(0,i)+'window.__x=c=>eval(c);'+html.slice(i+7);
const b=await pw.chromium.launch();const p=await b.newPage({viewport:{width:1000,height:700},deviceScaleFactor:3});
await p.route('**/*',r=>r.request().url()==='http://art.local/'?r.fulfill({contentType:'text/html',body:page}):r.abort());await p.goto('http://art.local/');
const src=fs.readFileSync(root+'/tools/art-source.js','utf8');
const art=await p.evaluate(src=>{const {wreath,scene,santaHead,DOO}=__x(src);const C=__x('C'),o={};
 for(let i=0;i<8;i++){o['gift'+i]=[120,130,__x('giftSvg')(i)];o['wreath'+i]=[180,184,wreath(i)]}
 o.scene=[470,238,`<svg viewBox="0 0 470 238">${scene}</svg>`];
 o.santa=[124,124,`<svg viewBox="-58 -164 124 124"><g filter="url(#cray)"><circle cx="4" cy="-102" r="58" fill="${C.pine}"/>${santaHead}</g></svg>`];
 const cs=[C.mus,C.pink,C.blue,C.paper,'#7fae8c'];let d='M-190 4',L='',k=0;for(let i=-1;i<3;i++){const a=i*190,h=46+(Math.abs(i)%2)*8;d+=`Q${a+95} ${h} ${a+190} 4`;[.14,.32,.5,.68,.86].forEach((t,j)=>{const n=((i+2)%2)*5+j,y=4*(1-t)**2+2*t*(1-t)*h+4*t*t;L+=`<g transform="translate(${a+190*t} ${y}) rotate(${(n*37%40)-20})"><path d="M-3-1H3V5H-3z" fill="#1f3d2e"/><path d="M-4 5C-8 11-6 18 0 22C6 18 8 11 4 5z" fill="${cs[(n*2+(n>4))%5]}"/></g>`})}
 o.lights=[380,62,`<svg viewBox="0 0 380 62" style="overflow:hidden"><g filter="url(#cray)"><path d="${d}" stroke="#1f3d2e" stroke-width="3" fill="none"/>${L}</g></svg>`];
 for(const [n,c] of [['doodles',{red:C.red,blue:'#5d8ba3',pine:C.pine,mus:'#c98a1f',bg:C.paper}],['doodles-dark',{red:'#e58a78',blue:'#aecbd8',pine:'#8fbf9f',mus:C.mus,bg:'#241813'}]])o[n]=[864,92,`<svg viewBox="0 0 864 92"><g filter="url(#cray)" fill="none" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round">${DOO.map((f,i)=>`<g transform="translate(${48+i*96} ${46+(i%2?4:-2)}) rotate(${(i*53%14)-7})">${f(c)}</g>`).join('')}</g></svg>`];return o},src);
fs.mkdirSync(root+'/site/art',{recursive:true});
for(const [n,[w,h,svg]] of Object.entries(art)){await p.evaluate(([w,h,svg])=>{const f=document.getElementById('cray').closest('svg').outerHTML;document.documentElement.style.background='transparent';document.body.style.cssText='margin:0;background:transparent';document.body.innerHTML=f+`<div style="width:${w}px;height:${h}px">${svg.replace('<svg ','<svg width="'+w+'" height="'+h+'" ')}</div>`},[w,h,svg]);
 await p.screenshot({path:'/tmp/a.png',omitBackground:true,clip:{x:0,y:0,width:w,height:h}});execSync(`convert /tmp/a.png -quality 86 -define webp:alpha-quality=95 -define webp:method=6 ${root}/site/art/${n}.webp`)}
await b.close();
