// Drive the installed Sho offline window over the WebView2 debugging port.
// Generic helpers only: find inputs and buttons by what the user sees, so this
// works without knowing the markup.
import fs from 'node:fs';
import path from 'node:path';
import puppeteer from 'puppeteer-core';

const OUT = process.env.SHOTS_DIR || 'shots';
const PORT = process.env.CDP_PORT || '9222';
fs.mkdirSync(OUT, { recursive: true });

const log = (...a) => console.log(...a);

async function connect() {
  for (let i = 0; i < 60; i++) {
    try {
      const b = await puppeteer.connect({ browserURL: `http://127.0.0.1:${PORT}`, defaultViewport: null });
      return b;
    } catch (e) {
      await new Promise(r => setTimeout(r, 1000));
    }
  }
  throw new Error('could not reach the WebView2 debugging port');
}

async function shot(page, name) {
  const p = path.join(OUT, `${name}.png`);
  await page.screenshot({ path: p });
  log(`shot ${name} ${p}`);
}

async function describe(page) {
  return await page.evaluate(() => {
    const vis = el => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
    const inputs = [...document.querySelectorAll('input,textarea,select')].filter(vis).map(el => ({
      tag: el.tagName.toLowerCase(), type: el.type || '', id: el.id || '', name: el.name || '',
      placeholder: el.placeholder || '', aria: el.getAttribute('aria-label') || '',
      label: (el.labels && el.labels[0] && el.labels[0].innerText) || '', value: el.value || ''
    }));
    const buttons = [...document.querySelectorAll('button,[role=button],a,input[type=submit]')].filter(vis)
      .map(el => (el.innerText || el.value || el.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' '))
      .filter(Boolean).slice(0, 80);
    return {
      url: location.href, title: document.title,
      heading: (document.querySelector('h1,h2,.title,.page-title') || {}).innerText || '',
      text: (document.body.innerText || '').replace(/\s+/g, ' ').slice(0, 600),
      inputs, buttons
    };
  });
}

async function setInput(page, matchers, value) {
  return await page.evaluate((matchers, value) => {
    const vis = el => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
    const els = [...document.querySelectorAll('input,textarea')].filter(vis);
    for (const el of els) {
      const hay = [el.placeholder, el.name, el.id, el.getAttribute('aria-label'),
        (el.labels && el.labels[0] && el.labels[0].innerText) || ''].join(' ').toLowerCase();
      if (matchers.some(m => hay.includes(m.toLowerCase()))) {
        const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement : HTMLInputElement;
        const setter = Object.getOwnPropertyDescriptor(proto.prototype, 'value').set;
        setter.call(el, value);
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        el.focus();
        return `set ${el.tagName} ${el.placeholder || el.name || el.id} = ${value}`;
      }
    }
    return 'no input matched ' + JSON.stringify(matchers);
  }, matchers, value);
}

async function clickText(page, labels) {
  return await page.evaluate((labels) => {
    const vis = el => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
    const els = [...document.querySelectorAll('button,[role=button],a,.btn,input[type=submit],div,span')].filter(vis);
    for (const want of labels) {
      const hit = els.find(el => {
        const t = (el.innerText || el.value || '').trim().replace(/\s+/g, ' ');
        return t === want;
      });
      if (hit) { hit.click(); return 'clicked exact ' + want; }
      const loose = els.find(el => {
        const t = (el.innerText || el.value || '').trim().replace(/\s+/g, ' ');
        return t.includes(want) && t.length < want.length + 30;
      });
      if (loose) { loose.click(); return 'clicked loose ' + want + ' in "' + (loose.innerText || '').trim().slice(0, 40) + '"'; }
    }
    return 'no button matched ' + JSON.stringify(labels);
  }, labels);
}

async function go(page, hash) {
  const base = await page.evaluate(() => location.origin + location.pathname);
  await page.goto(base + hash, { waitUntil: 'domcontentloaded' });
  await new Promise(r => setTimeout(r, 2500));
}

const steps = [];
const run = async (name, fn) => {
  try { const r = await fn(); log(`STEP ${name} ok ${r === undefined ? '' : JSON.stringify(r)}`); }
  catch (e) { log(`STEP ${name} FAILED ${e.message}`); }
};

const browser = await connect();
const pages = await browser.pages();
log('pages=' + pages.map(p => p.url()).join(' | '));
let page = pages.find(p => p.url().startsWith('http://127.0.0.1')) || pages[0];
await page.setViewport({ width: 1400, height: 900 }).catch(() => {});
page.on('console', m => { if (m.type() === 'error') log('console_error ' + m.text().slice(0, 200)); });
page.on('requestfailed', r => log('request_failed ' + r.url().slice(0, 160)));
page.on('response', async r => {
  const u = r.url();
  if (u.includes('/api/') && r.status() >= 400) log(`http_${r.status()} ${u.replace(/^http:\/\/127\.0\.0\.1:\d+/, '')}`);
});

await run('initial', async () => { const d = await describe(page); await shot(page, '60-ui-initial'); log(JSON.stringify(d, null, 1)); return d.url; });

if (process.env.DO_UI === '1') {
  // setup: name, phone, password, then the app
  await run('setup-form', async () => {
    log(await setInput(page, ['اسم', 'name'], 'إسلام تجربة'));
    log(await setInput(page, ['موبايل', 'هاتف', 'phone'], '01000000001'));
    log(await setInput(page, ['باسورد', 'كلمة', 'password', 'سر'], 'secret1'));
    const d = await describe(page);
    log(JSON.stringify(d.inputs));
    return 'filled';
  });
  await run('setup-submit', async () => {
    const r = await clickText(page, ['إعداد', 'حفظ', 'دخول', 'تسجيل', 'ابدأ']);
    await new Promise(r2 => setTimeout(r2, 4000));
    await shot(page, '61-after-setup');
    return r;
  });
  await run('login', async () => {
    const d = await describe(page);
    log(JSON.stringify(d.inputs));
    if (d.inputs.length) {
      log(await setInput(page, ['موبايل', 'هاتف', 'phone'], '01000000001'));
      log(await setInput(page, ['باسورد', 'كلمة', 'password', 'سر'], 'secret1'));
      log(await clickText(page, ['دخول', 'تسجيل الدخول', 'Login']));
      await new Promise(r => setTimeout(r, 5000));
      await shot(page, '62-after-login');
    }
    return 'done';
  });
  await run('sale-screen', async () => {
    await go(page, '#/sales');
    await shot(page, '63-sales');
    const d = await describe(page);
    log(JSON.stringify({ url: d.url, buttons: d.buttons, inputs: d.inputs, text: d.text }, null, 1));
    return d.url;
  });
}

for (const hash of ['#/dash', '#/sales', '#/purchases', '#/services', '#/']) {
  await run('visit ' + hash, async () => {
    await go(page, hash);
    const name = '70' + hash.replace(/[^a-z]/gi, '') || 'root';
    await shot(page, name);
    const d = await describe(page);
    return { url: d.url, heading: d.heading, text: d.text.slice(0, 200) };
  });
}

await browser.disconnect();
log('DONE');
