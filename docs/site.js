'use strict';
const $ = selector => document.querySelector(selector);
const $$ = selector => [...document.querySelectorAll(selector)];
const reduce = matchMedia('(prefers-reduced-motion: reduce)');
const pressed = el => el.getAttribute('aria-pressed') === 'true';
const animate = (el, frames, options) => {
  if (!reduce.matches) el.animate(frames, {duration: 500, easing: 'cubic-bezier(.2,.75,.23,1)', ...options});
};

const platformButtons=$$('[data-os]');
const detectedOS=/^Win/i.test(navigator.userAgentData?.platform || navigator.platform) ? 'windows' : 'macos';
function osFromHash(){
  if (location.hash==='#windows'||location.hash==='#win-safety') return 'windows';
  if (location.hash==='#macos'||location.hash==='#safety') return 'macos';
  return document.documentElement.dataset.platform || detectedOS;
}
function setPlatform(os) {
  document.documentElement.dataset.platform=os;
  platformButtons.forEach(b=>b.setAttribute('aria-pressed',b.dataset.os===os));
}
setPlatform(osFromHash());
const nav = $('#sections'), toggle = $('#toggle-nav');
function setMenu(open) {
  toggle.setAttribute('aria-expanded', open);
  toggle.setAttribute('aria-label', open ? '收起导航' : '展开导航');
  nav.classList.toggle('open', open);
  if (open) animate(nav, [{opacity:0,transform:'translateY(-8px)'},{opacity:1,transform:'none'}],{duration:220});
}
toggle.onclick = () => setMenu(!nav.classList.contains('open'));
document.addEventListener('click', event => { if (!toggle.contains(event.target)) setMenu(false) });
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && nav.classList.contains('open')) {setMenu(false); toggle.focus()}
});

const hero = $('.hero'), panel = $('.window');
for (const [i, el] of [...$$('.hero-copy > *'), panel].entries()) {
  animate(el, [{opacity:0,transform:'translateY(' + (i === 5 ? 32 : 15) + 'px)'},{opacity:1,transform:'translateY(0)'}],
          {delay:i*65, duration:680,fill:'backwards'});
}
const modeBtns = $$('.mode button');
modeBtns.forEach((button, index) => {
  button.onclick = () => {
    panel.classList.toggle('dark', index === 1);
    modeBtns.forEach((b,i) => b.setAttribute('aria-pressed', i===index));
    $$('.screens').forEach(pair=>[...pair.children].forEach((img,i)=>img.setAttribute('aria-hidden', i!==index)));
    animate(button.querySelector('svg'),[{transform:'rotate(-65deg) scale(.6)'},{transform:'none'}],{duration:360});
  };
});

// Atmospheric signal traces are decorative. Cache each fan of curves so that
// motion only composites two bitmaps, even on Retina displays.
const wave = $('#waves'), ctx = wave.getContext('2d');
let w=0, h=0, pixelRatio=1, layers=[], raf=0, inView=true, last=0, cursor=0, target=0;
function ribbon(side) {
  const layer=document.createElement('canvas');
  layer.width=wave.width; layer.height=wave.height;
  const brush=layer.getContext('2d');
  brush.scale(pixelRatio,pixelRatio);
  if(side){brush.translate(w,0);brush.scale(-1,1)}
  const gradient=brush.createLinearGradient(0,0,w*.6,0);
  gradient.addColorStop(0,side?'#6875ff':'#07bbbd');
  gradient.addColorStop(.42,side?'#3f82fd':'#0abddd');
  gradient.addColorStop(.85,'#5786fb28');
  gradient.addColorStop(1,'#5d82ef00');
  brush.strokeStyle=gradient;
  const count=w<600?31:51;
  const amplitude = w < 650 ? 0.67 : 1;
  for(let i=0;i<count;i++){
    const k=i/(count-1), f=Math.sin(k*Math.PI);
    const y=(v)=>h*(.59+(v-.59)*amplitude);
    brush.beginPath();
    brush.moveTo(-.06*w,y(.49+k*.29));
    brush.bezierCurveTo(.065*w,y(.37+k*.54),.062*w,y((side ? .11 : .18)+k*.57),.182*w,y(.48+.19*k+.085*f));
    brush.bezierCurveTo(.278*w,y(.73-.09*k+.12*f),.3*w,y(.93-.47*k),.63*w,y(.50+.32*k));
    brush.lineWidth=i%10===0?1.1:.75;
    brush.globalAlpha=(side ? .45 : .50)*(.42+f*.58);
    brush.stroke();
  }
  return layer;
}
function paint(t){
  raf=0;
  const moving=inView && !document.hidden && !reduce.matches;
  if(moving) raf=requestAnimationFrame(paint);
  if(moving && t-last<33)return;
  last=t;
  cursor+=(target-cursor)*.08;
  ctx.clearRect(0,0,w,h);
  for(let i=0;i<2;i++){
    const phase=t/1800+i*2;
    const dx=moving?Math.sin(phase)*8+cursor*12:0;
    const dy=moving?Math.cos(phase)*13+cursor*(i?11:-11):0;
    ctx.drawImage(layers[i],-24+dx,dy,w+48,h);
  }
}
function play(){
  cancelAnimationFrame(raf);
  if(layers.length)paint(performance.now()+40);
}
function resize(){
  w=wave.clientWidth; h=wave.clientHeight;
  pixelRatio=Math.min(2,devicePixelRatio || 1);
  wave.width=w*pixelRatio; wave.height=h*pixelRatio;
  ctx.setTransform(pixelRatio,0,0,pixelRatio,0,0);
  layers=[ribbon(0),ribbon(1)];
  play();
}
resize();
new ResizeObserver(resize).observe(wave);
new IntersectionObserver(([entry])=>{inView=entry.isIntersecting;play()}).observe(wave);
document.addEventListener('visibilitychange',play);
reduce.addEventListener('change',play);
hero.addEventListener('pointermove',e=>{target=(e.clientX/w-.5)*2},{passive:true});
hero.onpointerleave=()=>{target=0};
const sections=$$('nav a').map(a=>[a,$(a.hash)]);
let scrolling=false;
function syncScroll(){
  scrolling=false;
  const total=document.documentElement.scrollHeight-innerHeight;
  const fraction=total>0?Math.min(1,Math.max(0,scrollY/total)):0;
  $('.scroll-line').style.transform='scaleX('+fraction+')';
  $('#header').classList.toggle('scrolled',scrollY>20);
  let current=sections.filter(([,s])=>s.getBoundingClientRect().top<innerHeight*.48).pop();
  if(fraction>.97)current=sections.at(-1);
  for(const [link] of sections){
    if(link===current?.[0])link.setAttribute('aria-current','location');
    else link.removeAttribute('aria-current');
  }
}
syncScroll();
window.addEventListener('scroll',()=>{if(!scrolling){scrolling=true;requestAnimationFrame(syncScroll)}},{passive:true});

// Local illustration data only. The page never samples the visitor's computer.
const metrics={
  cpu:['CPU','28.4','%','折线显示全机 CPU 负载的变化。'],
  ram:['内存','83.6','%','占比环显示已用内存的估算比例。'],
  disk:['磁盘读 / 写','18.4 / 8.7','MB/s','上读下写，较快的一项占满读写条。'],
  net:['网络收 / 发','56 / 12','kB/s','双向线上方表示接收，下方表示发送。']
};
const themes=[
  ['极光','#057268','#5544b0','#91e6d6','#c2b1ff'],
  ['冰川','#144ebe','#096978','#7fbcff','#83efe9'],
  ['星云','#6b34c6','#a32a7a','#b390fb','#ffa3d7'],
  ['日落','#a4450f','#b12655','#ffc16c','#fe88a6'],
  ['樱霞','#b02262','#a13a29','#ff99bd','#ffbc97'],
  ['青林','#356619','#096958','#b7ef85','#4adfbd']
];
function chart(key){
  const paths={
    cpu:'<path pathLength="1" d="M1 19 9 16 18 18 26 11 34 15 40 14 45 4 51 16 61 14 67 21 75 17 81 7 89 13 99 11"/>',
    ram:'<circle cx="50" cy="13" r="10" opacity=".16" stroke-width="4"/><circle cx="50" cy="13" r="10" stroke-dasharray="52.53 62.83" transform="rotate(-90 50 13)" stroke-width="4"/>',
    disk:'<path d="M3 7H97 M3 19H47" stroke-width="6"/>',
    net:'<path d="M1 11 16 9 24 4 33 11 42 7 55 10 67 2 75 8 83 5 92 11 99 9 M1 15 16 16 27 21 39 15 52 19 62 16 71 23 81 16 99 18"/>'
  };
  return '<svg viewBox="0 0 100 26" aria-hidden="true">'+paths[key]+'</svg>';
}
const choices=$$('.choices button'), charts=$('#charts'), sample=$('#sample'), micro=$('#micro');
function renderDemo(){
  const windows=document.documentElement.dataset.platform==='windows';
  const keys=choices.filter(pressed).map(el=>el.dataset.key);
  micro.innerHTML=keys.map(k=>'<span>'+(charts.checked?chart(k):'')+({cpu:'CPU 28%',ram:'内存 84%',disk:'读 18.4 MB/s<br>写 8.7 MB/s',net:'收 56 kB/s<br>发 12 kB/s'}[k])+'</span>').join('');
  sample.innerHTML='<h3>本机性能 <span>'+(windows?'浮条预览':'菜单栏预览')+'</span></h3><div class="readings">'+keys.map(k=>{
    const [name,value,unit]=metrics[k];
    return '<div>'+name+'<strong>'+value+' <small>'+unit+'</small></strong>'+(charts.checked?chart(k):'')+'</div>';
  }).join('')+'</div>';
  $('#hint').textContent=charts.checked ? (windows?'收起主窗口，浮条仍保留所选读数。展开「显示设置」可调整位置、字号和列数。':keys.map(k=>metrics[k][3]).join('')):(windows?'仅显示数字。可在「显示设置」中打开浮条趋势。':'仅显示读数。应用中还可以为每项指标单独开关图表。');
  $$('.readings svg').forEach(svg=>animate(svg,[{clipPath:'inset(0 100% 0 0)'},{clipPath:'inset(0 0% 0 0)'}],{duration:650}));
  animate(micro,[{opacity:.2,transform:'translateY(-4px)'},{opacity:1,transform:'none'}],{duration:280});
}
choices.forEach(button=>button.onclick=()=>{
  if(pressed(button)&&choices.filter(pressed).length===1){$('#hint').textContent='请至少保留一项，先选中其他指标即可切换。';return}
  button.setAttribute('aria-pressed',!pressed(button));
  renderDemo();
});
charts.onchange=renderDemo;
themes.forEach(([name,a,b,light,tint],i)=>{
  const button=document.createElement('button');
  button.setAttribute('aria-label',name+'主题');
  button.setAttribute('aria-pressed',i===0);
  button.style.background='linear-gradient(125deg,'+light+','+tint+')';
  button.onclick=()=>{
    $$('.swatches button').forEach(el=>el.setAttribute('aria-pressed',el===button));
    $('#color-name').textContent=name;
    const style=$('#playground').style;
    for(const [key,value] of Object.entries({a,b,light,tint}))style.setProperty('--'+key,value);
    animate($('.island'),[{filter:'saturate(.55)'},{filter:'saturate(1)'}],{duration:420});
    renderDemo();
  };
  $('.swatches').append(button);
});
function changePlatform(os){
  setPlatform(os);
  renderDemo();
  animate(panel,[{opacity:.4,transform:'translateY(6px)'},{opacity:1,transform:'none'}],{duration:320});
  syncScroll();
}
platformButtons.forEach(button=>button.onclick=()=>{
  const inGuide=button.closest('#install');
  const os=button.dataset.os;
  history.replaceState(null,'','#'+os);
  changePlatform(os);
  if(inGuide) $('#install').scrollIntoView({behavior:'instant'});
});
window.addEventListener('hashchange',()=>{
  const os=osFromHash();
  if(document.documentElement.dataset.platform!==os)changePlatform(os);
});
renderDemo();
const observer=new IntersectionObserver(entries=>{
  entries.forEach(entry=>{
    if(!entry.isIntersecting)return;
    observer.unobserve(entry.target);
    if(entry.target.classList.contains('highlights')){
      [...entry.target.children].forEach((el,i)=>animate(el.querySelector('svg'),[{transform:'scale(.6)',opacity:0},{transform:'none',opacity:1}],{delay:i*140}));
    } else if(entry.target.classList.contains('island')){
      animate(sample,[{transform:'translateY(-28px) scale(.92)',opacity:.1},{transform:'none',opacity:1}],{duration:720});
    } else {
      [...entry.target.children].forEach((el,i)=>animate(el,[{transform:'translateX(22px)',opacity:.15},{transform:'none',opacity:1}],{delay:i*120}));
    }
  });
},{threshold:.24});
$$('.highlights,.island,.guide ol').forEach(el=>observer.observe(el));
$$('details').forEach(item=>item.ontoggle=()=>{
  if(item.open)animate(item.querySelector('p'),[{opacity:0,transform:'translateY(-6px)'},{opacity:1,transform:'none'}],{duration:280});
});
$('#copy-hash').onclick=async()=>{
  try{await navigator.clipboard.writeText($('#hash').textContent);$('#copy-feedback').textContent='校验值已复制'}
  catch{$('#copy-feedback').textContent='请选中上方校验值手动复制'}
};

// macOS captures and Windows sample-data previews have independent selectors.
for (const group of $$('.layout-switch')) {
  const buttons=[...group.querySelectorAll('button')];
  buttons.forEach(button=>button.onclick=()=>{
    if(pressed(button))return;
    for(const option of buttons){
      const current=option===button;
      option.setAttribute('aria-pressed',current);
      const shot=document.getElementById(option.dataset.layout || option.dataset.shot);
      shot.hidden=!current;
      if(current)animate(shot,[{opacity:0,transform:'translateY(8px) scale(.96)'},{opacity:1,transform:'none'}],{duration:340});
    }
  });
}
