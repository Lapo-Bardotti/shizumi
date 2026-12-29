// Visit statistics (Cloudflare Web Analytics): nothing loads before the visitor accepts, and the footer reopens the choice.
(() => {
const CHAVE = 'shizumi-estatisticas';
const T = {
  en: {
    title: 'May we count your visit?',
    text: 'Cloudflare statistics, without cookies, show us which pages are seen and how fast they open. They only start if you accept.',
    more: 'Privacy policy', yes: 'Accept', no: 'Decline', change: 'Visit statistics',
  },
  pt: {
    title: 'Podemos contar a sua visita?',
    text: 'As estatísticas da Cloudflare, sem cookies, mostram quais páginas são vistas e se abrem rápido. Elas só começam se você aceitar.',
    more: 'Política de privacidade', yes: 'Aceitar', no: 'Recusar', change: 'Estatísticas de visita',
  },
};
// Without storage the choice lasts for this page only.
let escolha = null;
try { escolha = localStorage.getItem(CHAVE); } catch {}

let ligado = false;
function ligar() {
  if (ligado) return;
  ligado = true;
  const s = document.createElement('script');
  s.src = 'https://static.cloudflareinsights.com/beacon.min.js';
  s.dataset.cfBeacon = '{"token": "26533b0044cb4b5f8382dc44bd5e80fe"}';
  document.head.append(s);
}

const aviso = document.createElement('section');
aviso.className = 'consentimento';
aviso.hidden = true;
aviso.setAttribute('aria-labelledby', 'consentimento-titulo');
aviso.innerHTML = `<h2 id="consentimento-titulo" data-c="title"></h2>
<p><span data-c="text"></span> <a href="/privacidade" data-c="more"></a></p>
<div><button type="button" data-c="yes"></button><button type="button" data-c="no"></button></div>`;
const [sim, nao] = aviso.querySelectorAll('button');

const mudar = document.createElement('button');
mudar.type = 'button';
mudar.className = 'consentimento-mudar';
mudar.dataset.c = 'change';

function textos() {
  const d = T[document.documentElement.lang.startsWith('pt') ? 'pt' : 'en'];
  [mudar, ...aviso.querySelectorAll('[data-c]')].forEach(el => { el.textContent = d[el.dataset.c]; });
}

let voltar = false;
function fechar() {
  aviso.hidden = true;
  if (voltar) mudar.focus();
  voltar = false;
}
function escolher(valor) {
  escolha = valor;
  try { localStorage.setItem(CHAVE, valor); } catch {}
  fechar();
  if (valor === 'sim') ligar();
  // A script that already runs only stops with the page.
  else if (ligado) location.reload();
}
sim.addEventListener('click', () => escolher('sim'));
nao.addEventListener('click', () => escolher('nao'));
aviso.addEventListener('keydown', e => { if (e.key === 'Escape') fechar(); });
mudar.addEventListener('click', () => { aviso.hidden = false; voltar = true; sim.focus(); });

textos();
// The home page changes language without loading again.
new MutationObserver(textos).observe(document.documentElement, { attributeFilter: ['lang'] });
document.querySelector('footer .miolo > span').before(mudar);
document.body.prepend(aviso);
if (escolha === 'sim') ligar();
else if (escolha !== 'nao') aviso.hidden = false;
})();
