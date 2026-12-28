'use strict';
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
const $ = (s, e = document) => e.querySelector(s);

// The video on the front page, and the light it throws on the page around it.
const stage = $('#stage');
if (stage) {
  const frame = $('.frame', stage), ink = $('.light', stage).getContext('2d'), button = $('.play', stage);
  let now = $('video', stage), seen = true, last = 0;
  const paint = v => { try { ink.drawImage(v, 0, 0, 48, 32); } catch {} };
  const poster = new Image(); poster.onload = () => { if (now.readyState < 2) paint(poster); }; poster.src = now.poster;
  const tick = t => { if (seen && t - last > 66 && now.readyState >= 2) { last = t; paint(now); } requestAnimationFrame(tick); };
  requestAnimationFrame(tick);

  const show = () => { frame.classList.toggle('paused', now.paused); button.setAttribute('aria-label', now.paused ? 'Play the video' : 'Pause the video'); };
  let wanted = !still;
  button.onclick = () => { wanted = now.paused; wanted ? now.play() : now.pause(); };
  const listen = v => { v.onplay = v.onpause = () => v === now && show(); };
  listen(now);
  if (still) { now.removeAttribute('autoplay'); now.pause(); }
  show();
  new IntersectionObserver(([e]) => { seen = e.isIntersecting; if (!seen) now.pause(); else if (wanted) now.play().catch(show); }).observe(stage);

  for (const b of document.querySelectorAll('.swatches button')) b.onclick = () => {
    for (const o of document.querySelectorAll('.swatches button')) o.setAttribute('aria-pressed', o === b);
    // The new video starts at the same moment, over the old one, and then takes its place.
    const next = document.createElement('video'), old = now;
    Object.assign(next, { muted: true, loop: true, playsInline: true, src: b.dataset.src, className: 'out' });
    next.setAttribute('aria-label', old.getAttribute('aria-label'));
    old.after(next); now = next; listen(next);
    next.onloadeddata = () => { next.currentTime = old.currentTime; };
    next.onseeked = () => {
      next.onseeked = null;
      if (now !== next) { next.remove(); return; }
      if (wanted) next.play().catch(show);
      next.classList.remove('out'); paint(next);
      setTimeout(() => { for (const v of frame.querySelectorAll('video')) if (v !== now) v.remove(); }, 500);
    };
  };
}

// Before and after. Both videos keep the same time.
const compare = $('#compare');
if (compare) {
  const [after, before] = compare.querySelectorAll('video');
  $('input', compare).oninput = e => compare.style.setProperty('--at', e.target.value + '%');
  const pair = () => { if (Math.abs(before.currentTime - after.currentTime) > .07) before.currentTime = after.currentTime; };
  after.ontimeupdate = pair;
  if (still) { after.preload = before.preload = 'auto'; after.onloadeddata = () => { after.currentTime = 3; pair(); }; }
  new IntersectionObserver(([e]) => { for (const v of [after, before]) e.isIntersecting && !still ? v.play().catch(() => {}) : v.pause(); }, { threshold: .15 }).observe(compare);
}

// Cutting by words: these are the real times of the words in the sample.
const cutter = $('#cutter');
if (cutter) {
  const words = 'This 0,is, .3,um, .84,our 1.32,exhibition 1.56,planner. 2.22,I’ll 2.94,add 3.24,a 3.36,new 3.54,work. 3.66,Give 4.2,it 4.44,a 4.62,title, 4.8,and 5.22,choose 5.52,the 5.7,medium. 6,Then 6.72,I 7.02,save 7.26,it, 7.44,and 7.86,there 8.1,it 8.28,is, 8.52,ready 8.82,to 9.12,hang. 9.36'
    .match(/\S+ [\d.]+/g).map(s => { s = s.replace(/^,/, '').split(' '); return { w: s[0], a: +s[1] }; });
  const total = 16, end = 9.78, strip = $('.strip', cutter), out = $('output', cutter), script = $('.script', cutter), all = $('[data-do=all]', cutter), um = $('[data-do=um]', cutter);
  words.forEach((x, i) => { x.b = i + 1 < words.length ? words[i + 1].a : end; });
  const bits = [...words, { a: end, b: total }].map(x => { x.el = strip.appendChild(document.createElement('i')); return x; });
  for (const x of words) {
    const b = x.key = document.createElement('button');
    b.type = 'button'; b.textContent = x.w; b.setAttribute('aria-pressed', 'false'); b.title = 'Cut or bring back';
    b.onclick = () => { x.cut = !x.cut; draw(); };
    script.append(b);
  }
  const draw = () => {
    const w = strip.clientWidth, one = w / total;
    let length = 0, gone = false;
    for (const x of bits) {
      x.el.style.width = x.cut ? 0 : (x.b - x.a) * one + 'px';
      x.el.style.backgroundSize = w + 'px 100%'; x.el.style.backgroundPosition = -x.a * one + 'px 0';
      x.el.classList.toggle('seam', gone && !x.cut && x !== bits[0]);
      if (!x.cut) length += x.b - x.a;
      gone = !!x.cut; x.key?.setAttribute('aria-pressed', gone);
    }
    out.textContent = '0:' + length.toFixed(1).padStart(4, '0');
    all.disabled = !words.some(x => x.cut); um.disabled = words[2].cut;
  };
  um.onclick = () => { words[2].cut = true; draw(); };
  all.onclick = () => { for (const x of words) x.cut = false; draw(); };
  new ResizeObserver(draw).observe(strip);
}

// Docs: copy buttons, and the heading you're at.
for (const p of document.querySelectorAll('.prose pre')) {
  const box = document.createElement('div'), b = document.createElement('button');
  box.className = 'code'; b.className = 'copy'; b.type = 'button'; b.textContent = 'Copy';
  p.before(box); box.append(p, b);
  b.onclick = async () => { try { await navigator.clipboard.writeText(p.innerText.trimEnd()); b.textContent = 'Copied'; } catch { b.textContent = 'Press ⌘C'; getSelection().selectAllChildren(p); } setTimeout(() => { b.textContent = 'Copy'; }, 1600); };
}
const marks = [...document.querySelectorAll('.toc a')];
if (marks.length) {
  const heads = marks.map(a => document.getElementById(decodeURIComponent(a.hash.slice(1))));
  const mark = () => { let at = 0; heads.forEach((h, i) => { if (h.getBoundingClientRect().top < 130) at = i; }); if (innerHeight + scrollY > document.body.scrollHeight - 4) at = heads.length - 1; marks.forEach((a, i) => a.classList.toggle('here', i === at)); };
  addEventListener('scroll', mark, { passive: true }); mark();
}
