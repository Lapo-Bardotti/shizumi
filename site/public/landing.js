// Page: language (EN/PT, remembered), copy button, the border of the bar on scroll and the only movement of each section.
(() => {
document.documentElement.classList.add('js');

const T = {
  en: {
    _title: 'Shizumi · a quieter way to run your day, on your Mac',
    skip: 'Skip to content', navLabel: 'Sections', langLabel: 'Language',
    navFeatures: 'Features', navPrivacy: 'Privacy', navFaq: 'FAQ', navDownload: 'Download',
    nameTitle: 'A name that asks for quiet.',
    nameLead: '静み (shizumi) is built on 静, the character for quiet and still. The stone carries it on its back, and the app follows the same idea: Home shows your day, not everything you have.',
    nameAlt: 'A painted stone on moss. As you scroll it turns and shows 静み carved on its back.',
    gardenAlt: 'A painted Japanese stone garden: raked sand, a round stone with a calm face on the moss, a wooden porch, a stone lantern and a maple',
    sandLabel: 'Garden sand: move the mouse or a finger over it to leave a trail',
    stoneLabel: 'Shizumi stone: tap to make it rock', pebbleLabel: 'Pebble: tap to make it rock',
    heroTitle: 'A quieter way to run your day.',
    heroLead: 'Shizumi keeps your tasks, schedule, projects and money in one Mac app, and shows you only what matters today.',
    heroCta: 'Download for Mac', heroSecondary: 'See what it does', heroNote: 'Free · macOS 26 or later · Apple Silicon',
    hint: 'Run the mouse through the sand. Tap the stone.', smooth: 'Smooth the sand', soundLabel: 'Garden sound',
    whatTitle: 'One place for the work that fills your day.',
    whatLead: 'Most days are split between a to-do app, a calendar, a folder per client and a spreadsheet for bills. Shizumi puts them in one window and connects them: a task knows its project, the plan knows your meetings, and a payment knows its contract.',
    what1t: 'Tasks and projects', what1: 'Every task in one list, tied to the project and client it belongs to.',
    what2t: 'Your week, with your calendar', what2: 'Work is planned around the meetings you already have.',
    what3t: 'Money, if you want it', what3: 'Contracts, payments and bills, in a module that stays off until you turn it on.',
    homeTag: 'Home', homeTitle: 'It starts with three things, not thirty.',
    homeLead: 'Home opens on up to three priorities picked from your open tasks, the inbox of things you jotted down, and what is coming next. The garden behind it follows the time of day and the weather where you are.',
    homeDetail: 'Jot something down from the menu bar without opening the app. It waits in the inbox until you give it a place.',
    homeAlt: 'Shizumi Home screen with the greeting, three priorities and the inbox',
    actTag: 'Activities', actTitle: 'Then the work, in a list or on a board.',
    actLead: 'Filter by project, status or date, save the views you come back to, and open any task beside the list. When a task is done, Shizumi keeps what proves it: a file, a link or a commit.',
    actDetail: '<kbd>⌘</kbd><kbd>K</kbd> finds any task. <kbd>⌘</kbd><kbd>N</kbd> creates one where you are.',
    actAlt: 'Activities screen with tasks grouped on a board',
    schTag: 'Schedule', schTitle: 'And a week it actually fits into.',
    schLead: 'Shizumi reads only the busy times in your calendars and plans work around them. It tells you when the week holds more than your available hours, and every replan can be undone.',
    schDetail: 'It adds an event to your calendar only after you confirm a preview of it.',
    schAlt: 'Schedule week view with planned work blocks next to calendar meetings',
    prjTag: 'Projects and clients', prjTitle: 'Every task leads back to its project.',
    prjLead: 'Deliverables, milestones, files, notes and risks live with the project. Clients get their own page with everything that is theirs.',
    finTag: 'Finance', finTitle: 'And the money, if you want it there.',
    finLead: 'Turn on Finance to follow contracts, payments, instalments and recurring bills, with a reminder before each due date.',
    prjAlt: 'A project page with deliverables, signals from the data, risks and history',
    finAlt: 'Finance overview with money received, money to receive, income by month and upcoming payments',
    privTitle: 'And all of it stays on your Mac.',
    privLead: 'Shizumi has no account and no server of its own. Your data is a database file on your disk, and nothing leaves it unless you turn on something that needs to.',
    priv1t: 'No account', priv1: 'Open it and start. Back up everything, or restore it, from Settings.',
    priv2t: 'Calendar, busy times only', priv2: 'Titles, notes and guests are never read.',
    priv3t: 'An assistant you can switch off', priv3: 'Use a local model, a provider you pick, or none. It suggests, and nothing changes until you confirm.',
    priv4t: 'Signed updates', priv4: 'The app checks shizumi.app once a day and installs only versions signed with our key.',
    dlTitle: 'Download Shizumi', dlVersion: 'Version 0.1.0', dlNotes: "What's new", dlButton: 'Download .dmg',
    reqSystem: 'System', reqSystemV: 'macOS 26 or later', reqChip: 'Chip', reqChipV: 'Apple Silicon (M1 or newer)', reqPrice: 'Price', reqPriceV: 'Free',
    cmdLabel: 'Or from Terminal: downloads and opens the disk image, with no first-launch prompt.',
    copy: 'Copy', copied: 'Copied', copiedMsg: 'Command copied. Paste it in Terminal.', copyFail: 'Could not copy. Select the command and press ⌘C.',
    firstTitle: 'Downloaded with the button? macOS asks once before opening it.',
    first1: 'Drag Shizumi to <b>Applications</b> and open it. When macOS says it could not be opened, click <b>Done</b>.',
    first2: 'Open <b>System Settings › Privacy &amp; Security</b>, scroll to <b>Security</b> and click <b>Open Anyway</b>.',
    first3: 'Confirm with your password or Touch ID. From then on it opens like any other app.',
    faqTitle: 'Questions',
    q1: 'Is Shizumi free?', a1: 'Yes. Download it and use all of it, with no account and no trial period.',
    q2: 'Why does macOS ask before opening it?', a2: 'Shizumi is not notarized by Apple, so macOS asks you to confirm the first time you open a copy downloaded in the browser. The steps are in the download section. The Terminal command skips this prompt.',
    q3: 'Where is my data?', a3: "In a database inside the app's own folder on your Mac. There is no copy anywhere else. Settings has backup and restore for everything, files included.",
    q4: 'Does it work offline?', a4: 'Yes. Only the weather on Home, update checks, and services you turn on yourself (an assistant provider, GitHub) use the network.',
    q5: 'How do updates work?', a5: 'Once a day the app checks shizumi.app for a new version and asks before installing it. To check now, or to turn the daily check off, use the Shizumi menu.',
    q6: 'Is there an iPhone or Windows version?', a6: 'No. Shizumi is a Mac app only.',
    footNotes: 'Release notes', footPrivacy: 'Privacy policy',
  },
  pt: {
    _title: 'Shizumi · um dia mais quieto, no seu Mac',
    skip: 'Pular para o conteúdo', navLabel: 'Seções', langLabel: 'Língua',
    navFeatures: 'Funções', navPrivacy: 'Privacidade', navFaq: 'Perguntas', navDownload: 'Baixar',
    nameTitle: 'Um nome que pede calma.',
    nameLead: '静み (shizumi) nasce de 静, o caractere de quieto e parado. A pedra leva o nome nas costas, e o app segue a mesma ideia: o Início mostra o seu dia, não tudo o que você tem.',
    nameAlt: 'Uma pedra pintada sobre o musgo. Conforme você rola a página, ela gira e mostra 静み gravado nas costas.',
    gardenAlt: 'Jardim japonês de pedras pintado: areia rastelada, uma pedra redonda com rosto calmo sobre o musgo, uma varanda de madeira, uma lanterna de pedra e um bordo',
    sandLabel: 'Areia do jardim: passe o mouse ou o dedo para deixar um rastro',
    stoneLabel: 'Pedra Shizumi: toque para ela balançar', pebbleLabel: 'Pedrinha: toque para ela balançar',
    heroTitle: 'Um dia mais quieto começa aqui.',
    heroLead: 'O Shizumi junta suas tarefas, sua agenda, seus projetos e suas finanças num app de Mac, e mostra só o que importa hoje.',
    heroCta: 'Baixar para Mac', heroSecondary: 'Ver o que ele faz', heroNote: 'Grátis · macOS 26 ou mais novo · Apple Silicon',
    hint: 'Passe o mouse na areia. Toque na pedra.', smooth: 'Alisar a areia', soundLabel: 'Som do jardim',
    whatTitle: 'Um lugar só para o trabalho que enche o seu dia.',
    whatLead: 'A maioria dos dias fica dividida entre um app de tarefas, uma agenda, uma pasta por cliente e uma planilha de contas. O Shizumi põe tudo numa janela e liga as partes: a tarefa sabe de que projeto é, o plano conhece suas reuniões e o pagamento sabe de que contrato veio.',
    what1t: 'Tarefas e projetos', what1: 'Todas as tarefas numa lista, ligadas ao projeto e ao cliente de cada uma.',
    what2t: 'Sua semana, com a sua agenda', what2: 'O trabalho é planejado em volta das reuniões que você já tem.',
    what3t: 'Dinheiro, se você quiser', what3: 'Contratos, pagamentos e contas, num módulo que fica desligado até você ligar.',
    homeTag: 'Início', homeTitle: 'Tudo começa com três coisas, não com trinta.',
    homeLead: 'O Início abre com até três prioridades tiradas das suas tarefas abertas, a caixa de entrada com o que você anotou e o que vem a seguir. O jardim ao fundo acompanha a hora do dia e o tempo onde você está.',
    homeDetail: 'Anote algo pela barra de menus sem abrir o app. Fica na caixa de entrada até você dar um lugar.',
    homeAlt: 'Tela de Início do Shizumi com a saudação, três prioridades e a caixa de entrada',
    actTag: 'Atividades', actTitle: 'Depois, o trabalho, em lista ou em quadro.',
    actLead: 'Filtre por projeto, situação ou data, guarde as vistas que você usa e abra qualquer tarefa ao lado da lista. Quando uma tarefa termina, o Shizumi guarda o que prova a entrega: um arquivo, um link ou um commit.',
    actDetail: '<kbd>⌘</kbd><kbd>K</kbd> acha qualquer tarefa. <kbd>⌘</kbd><kbd>N</kbd> cria uma onde você está.',
    actAlt: 'Tela de Atividades com tarefas num quadro',
    schTag: 'Cronograma', schTitle: 'E uma semana em que ele cabe de verdade.',
    schLead: 'O Shizumi lê só os horários ocupados das suas agendas e planeja o trabalho em volta deles. Avisa quando a semana pede mais horas do que você tem, e todo replanejamento pode ser desfeito.',
    schDetail: 'Ele só cria um evento na sua agenda depois que você confirma a prévia.',
    schAlt: 'Semana do Cronograma com blocos de trabalho ao lado das reuniões da agenda',
    prjTag: 'Projetos e clientes', prjTitle: 'Cada tarefa leva de volta ao seu projeto.',
    prjLead: 'Entregáveis, marcos, arquivos, notas e riscos ficam com o projeto. Cada cliente tem uma página com tudo o que é dele.',
    finTag: 'Financeiro', finTitle: 'E o dinheiro, se você quiser ele ali.',
    finLead: 'Ligue o Financeiro para acompanhar contratos, recebimentos, parcelas e contas que se repetem, com lembrete antes de cada vencimento.',
    prjAlt: 'Página de um projeto com entregáveis, sinais nos dados, riscos e histórico',
    finAlt: 'Visão geral do Financeiro com recebido, a receber, receitas por mês e próximos recebimentos',
    privTitle: 'E tudo isso fica no seu Mac.',
    privLead: 'O Shizumi não tem conta nem servidor próprio. Seus dados são um arquivo de banco de dados no seu disco, e nada sai dali sem você ligar algo que precise.',
    priv1t: 'Sem conta', priv1: 'Abra e comece. Faça backup de tudo, ou restaure, em Configurações.',
    priv2t: 'Agenda, só horários ocupados', priv2: 'Títulos, notas e convidados nunca são lidos.',
    priv3t: 'Um assistente que você pode desligar', priv3: 'Use um modelo local, um provedor que você escolher ou nenhum. Ele sugere, e nada muda sem a sua confirmação.',
    priv4t: 'Atualizações assinadas', priv4: 'O app consulta shizumi.app uma vez por dia e só instala versões assinadas com a nossa chave.',
    dlTitle: 'Baixar o Shizumi', dlVersion: 'Versão 0.1.0', dlNotes: 'O que mudou', dlButton: 'Baixar .dmg',
    reqSystem: 'Sistema', reqSystemV: 'macOS 26 ou mais novo', reqChip: 'Chip', reqChipV: 'Apple Silicon (M1 ou mais novo)', reqPrice: 'Preço', reqPriceV: 'Grátis',
    cmdLabel: 'Ou pelo Terminal: baixa e abre a imagem de disco, sem a confirmação da primeira abertura.',
    copy: 'Copiar', copied: 'Copiado', copiedMsg: 'Comando copiado. Cole no Terminal.', copyFail: 'Não deu para copiar. Selecione o comando e use ⌘C.',
    firstTitle: 'Baixou pelo botão? O macOS pede uma confirmação na primeira vez.',
    first1: 'Arraste o Shizumi para <b>Aplicativos</b> e abra. Quando o macOS disser que não pôde abrir, clique em <b>OK</b>.',
    first2: 'Abra <b>Ajustes do Sistema › Privacidade e Segurança</b>, role até <b>Segurança</b> e clique em <b>Abrir Mesmo Assim</b>.',
    first3: 'Confirme com a senha ou o Touch ID. Daí em diante ele abre como qualquer app.',
    faqTitle: 'Perguntas',
    q1: 'O Shizumi é grátis?', a1: 'Sim. Baixe e use tudo, sem conta e sem período de teste.',
    q2: 'Por que o macOS pede confirmação para abrir?', a2: 'O Shizumi não é notarizado pela Apple, então o macOS pede que você confirme na primeira vez que abre uma cópia baixada pelo navegador. Os passos estão na seção de download. O comando do Terminal evita essa confirmação.',
    q3: 'Onde ficam os meus dados?', a3: 'Num banco de dados dentro da pasta do próprio app, no seu Mac. Não existe cópia em outro lugar. Em Configurações há backup e restauração de tudo, arquivos incluídos.',
    q4: 'Funciona sem internet?', a4: 'Sim. Só o tempo no Início, a busca por atualizações e os serviços que você mesmo ligar (um provedor de assistente, o GitHub) usam a rede.',
    q5: 'Como funcionam as atualizações?', a5: 'Uma vez por dia o app procura uma versão nova em shizumi.app e pergunta antes de instalar. Para procurar agora, ou desligar a busca diária, use o menu Shizumi.',
    q6: 'Tem versão para iPhone ou Windows?', a6: 'Não. O Shizumi é só para Mac.',
    footNotes: 'Notas de versão', footPrivacy: 'Política de privacidade',
  },
};

const salvo = (() => { try { return localStorage.getItem('shizumi-lingua'); } catch { return null; } })();
let lingua = T[salvo] ? salvo : 'en';
const botoes = [...document.querySelectorAll('.lingua button')];

function aplicar(l) {
  const d = T[l]; lingua = l;
  document.documentElement.lang = l === 'pt' ? 'pt-BR' : 'en';
  document.title = d._title;
  document.querySelectorAll('[data-t]').forEach(el => { const v = d[el.dataset.t]; if (v != null) el.innerHTML = v; });
  document.querySelectorAll('[data-th]').forEach(el => { const v = d[el.dataset.th]; if (v != null) el.innerHTML = v; });
  document.querySelectorAll('[data-ta]').forEach(el => { const v = d[el.dataset.ta]; if (v == null) return;
    el.setAttribute(el.tagName === 'IMG' ? 'alt' : 'aria-label', v); });
  // the app screens in the language of the page
  document.querySelectorAll('img[data-tela]').forEach(im => { im.src = `/img/${l === 'pt' ? 'pt' : 'en'}/tela-${im.dataset.tela}.webp`; });
  botoes.forEach(b => b.setAttribute('aria-pressed', b.dataset.lang === l));
}
botoes.forEach(b => b.addEventListener('click', () => {
  aplicar(b.dataset.lang);
  try { localStorage.setItem('shizumi-lingua', b.dataset.lang); } catch {}
}));
if (lingua !== 'en') aplicar(lingua);
// The garden stones are created by the hero script, after this one; name them when they appear.
addEventListener('load', () => aplicar(lingua));

// Copy the command, with feedback that is visible and read by screen readers.
const copiar = document.getElementById('copiar'), estado = document.getElementById('copiar-estado');
copiar?.addEventListener('click', async () => {
  const d = T[lingua], rotulo = copiar.querySelector('span'), uso = copiar.querySelector('use');
  try {
    await navigator.clipboard.writeText(document.getElementById('cmd').textContent);
    copiar.classList.add('ok'); rotulo.textContent = d.copied; uso.setAttribute('href', '#i-check');
    estado.classList.remove('erro'); estado.textContent = d.copiedMsg;
  } catch {
    estado.classList.add('erro'); estado.textContent = d.copyFail;
    getSelection().selectAllChildren(document.getElementById('cmd'));
  }
  clearTimeout(copiar._t);
  copiar._t = setTimeout(() => { copiar.classList.remove('ok'); rotulo.textContent = T[lingua].copy; uso.setAttribute('href', '#i-copy'); }, 2400);
});

// Border of the top bar only after leaving the hero.
const topo = document.querySelector('.topo');
const marca = () => topo.classList.toggle('rolou', scrollY > 8);
addEventListener('scroll', marca, { passive: true }); marca();

// One movement per section: the main block settles when it comes into view, once.
if (matchMedia('(prefers-reduced-motion: reduce)').matches || !('IntersectionObserver' in window)) {
  document.querySelectorAll('.revela').forEach(el => el.classList.add('visto'));
} else {
  const io = new IntersectionObserver(es => es.forEach(e => { if (e.isIntersecting) { e.target.classList.add('visto'); io.unobserve(e.target); } }), { rootMargin: '0px 0px -12% 0px' });
  document.querySelectorAll('.revela').forEach(el => io.observe(el));
}
})();
// The hero garden: a painting with sand that keeps the trail of the finger or mouse
// and the Shizumi stone that wobbles when touched. The scene is a clear morning, fixed.
// Without WebGL the painting is still; with "reduce motion" nothing moves on its own.
(() => {
if (!document.getElementById('heroi')) return;
const W = 1360, H = 768;
const $ = id => document.getElementById(id);
const heroi = $('heroi'), palco = $('palco'), texto = $('texto-heroi'), areia = $('areia'), glc = $('gl'), fx = $('fx');
const dica = $('dica'), alisar = $('alisar'), somBtn = $('som'), controles = $('controles'), base = palco.querySelector('img.base');
const reduzir = matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---------- fixed scene: clear morning (the page is always light)
const cena = { pedras: [[489, 240, 31], [546, 237, 11], [450, 275, 14]] };
const nome = 'manha';

// ---------- sand of the painting, in image pixels
const AREIA = [[615,205],[760,198],[900,204],[1040,214],[1092,248],[1062,298],[1022,350],[1004,420],[1010,480],[1046,540],[1010,600],[980,648],[850,668],[700,678],[560,676],[470,648],[448,600],[440,560],[400,548],[352,520],[340,470],[300,420],[268,360],[300,338],[400,336],[530,330],[600,308],[640,268],[646,228]];
const caminho = new Path2D(); AREIA.forEach(([x, y], i) => i ? caminho.lineTo(x, y) : caminho.moveTo(x, y)); caminho.closePath();
const pc = document.createElement('canvas').getContext('2d');
const naAreia = p => pc.isPointInPath(caminho, p[0], p[1]);

// ---------- fit to the screen: garden on the right, text on the left; in portrait, text on top
let S = 1, OX = 0, OY = 0, retrato = false, px = 0, py = 0;
function encaixar() {
  const vw = heroi.clientWidth, vh = heroi.clientHeight; retrato = vw / vh < 1;
  // Same column as the top bar (.miolo): the text starts where the logo starts.
  const pad = Math.max(0, (vw - 1160) / 2) + Math.max(20, Math.min(56, vw * .05));
  if (retrato) {
    S = vw / 820; OX = -300 * S;
    texto.style.left = pad + 'px'; texto.style.top = '40px'; texto.style.transform = 'none'; texto.style.width = (vw - pad * 2) + 'px';
    OY = Math.max(texto.offsetTop + texto.offsetHeight - 150 * S, (texto.offsetTop + texto.offsetHeight + vh) / 2 - 440 * S);
    const y = Math.min(vh - 56, OY + 690 * S);
    controles.style.left = pad + 'px'; controles.style.top = y + 'px';
  } else {
    S = Math.min(vw * .6 / 1160, vh * .9 / 660); OX = vw - 1250 * S; OY = (vh - 768 * S) / 2 + vh * .02;
    texto.style.left = pad + 'px'; texto.style.top = '50%'; texto.style.transform = 'translateY(-46%)';
    texto.style.width = Math.min(470, OX + 150 * S - pad - 24) + 'px';
    const y = Math.min(vh - 60, OY + 684 * S);
    controles.style.right = Math.max(pad, vw - (OX + 1180 * S)) + 'px'; controles.style.top = y + 'px';
  }
  pedras.forEach((p, i) => { const [x, y, r] = cena.pedras[i], b = p.botao;
    const d = Math.max(r * 2.2, 44 / S); // touch target of at least 44 px on screen
    b.style.left = (x - d / 2) + 'px'; b.style.top = (y - d / 2) + 'px'; b.style.width = b.style.height = d + 'px'; });
  posicionar();
}
function posicionar() { palco.style.transform = `translate(${OX + px}px,${OY + py}px) scale(${S})`; }
function noPalco(e) { const r = heroi.getBoundingClientRect(); return [(e.clientX - r.left - OX - px) / S, (e.clientY - r.top - OY - py) / S]; }

// ---------- stones: invisible buttons over the painting; the shader does the wobble
const pedras = cena.pedras.map(([x, y, r], i) => {
  const b = document.createElement('button'); b.className = 'pedra-botao'; b.type = 'button';
  b.setAttribute('aria-label', i === 0 ? 'Shizumi stone' : 'Pebble'); b.dataset.ta = i === 0 ? 'stoneLabel' : 'pebbleLabel';
  palco.appendChild(b); return { botao: b, t: -1, amp: i === 0 ? .14 : .22 };
});
addEventListener('resize', encaixar); encaixar();

// ---------- sand physics: a height field. The finger digs a groove and the sand taken goes to the sides;
// then it settles so no slope is steeper than sand can hold. The trail stays until smoothed.
const G = 2, GW = W / G, GH = H / G, hf = new Float32Array(GW * GH), mascara = new Uint8Array(GW * GH), hb = new Uint8Array(GW * GH).fill(128);
{ const c = document.createElement('canvas'); c.width = GW; c.height = GH; const x = c.getContext('2d'); x.scale(1 / G, 1 / G); x.fill(caminho);
  const d = x.getImageData(0, 0, GW, GH).data; for (let i = 0; i < GW * GH; i++) mascara[i] = d[i * 4 + 3] > 140 ? 1 : 0; }
let D = null;
function sujar(x0, y0, x1, y1) { x0 = Math.max(1, x0 | 0); y0 = Math.max(1, y0 | 0); x1 = Math.min(GW - 2, Math.ceil(x1)); y1 = Math.min(GH - 2, Math.ceil(y1));
  D = D ? [Math.min(D[0], x0), Math.min(D[1], y0), Math.max(D[2], x1), Math.max(D[3], y1)] : [x0, y0, x1, y1]; }
const pesos = [];
function carimbo(x, y, ux, uy, fundo, raio) {
  const gx = x / G, gy = y / G, r0 = raio / G, r1 = r0 * 2.7;
  const X0 = Math.max(1, Math.floor(gx - r1)), X1 = Math.min(GW - 2, Math.ceil(gx + r1)), Y0 = Math.max(1, Math.floor(gy - r1)), Y1 = Math.min(GH - 2, Math.ceil(gy + r1));
  let tirada = 0;
  for (let j = Y0; j <= Y1; j++) for (let i = X0; i <= X1; i++) { const k = j * GW + i; if (!mascara[k]) continue; const d = Math.hypot(i - gx, j - gy);
    if (d < r0) { const alvo = -fundo * (.5 + .5 * Math.cos(Math.PI * d / r0)); if (hf[k] > alvo) { tirada += hf[k] - alvo; hf[k] = alvo; } } }
  if (tirada <= 0) return;
  let soma = 0; pesos.length = 0; const parado = !(ux || uy);
  for (let j = Y0; j <= Y1; j++) for (let i = X0; i <= X1; i++) { const k = j * GW + i; if (!mascara[k]) continue; const ox = i - gx, oy = j - gy, d = Math.hypot(ox, oy);
    if (d < r0 * .8 || d > r1) continue; const t = (d - r0 * 1.5) / (r0 * .55); let w = Math.exp(-t * t);
    if (!parado) { const lado = Math.abs(ox * uy - oy * ux) / d, frente = Math.max(0, (ox * ux + oy * uy) / d); w *= .2 + .8 * lado + .45 * frente; }
    w *= .85 + .3 * Math.random(); pesos.push(k, w); soma += w; }
  if (soma > 0) for (let n = 0; n < pesos.length; n += 2) hf[pesos[n]] += tirada * pesos[n + 1] / soma;
  sujar(X0 - 2, Y0 - 2, X1 + 2, Y1 + 2);
}
const MAXS = .55;
function assentar(r, it) {
  for (let n = 0; n < it; n++) for (let j = r[1]; j < r[3]; j++) for (let i = r[0]; i < r[2]; i++) { const k = j * GW + i; if (!mascara[k]) continue;
    for (const q of [k + 1, k + GW]) { if (!mascara[q]) continue; const df = hf[k] - hf[q], a = Math.abs(df); if (a > MAXS) { const t = (a - MAXS) * .25 * Math.sign(df); hf[k] -= t; hf[q] += t; } } }
}
let percurso = 0, fundura = 1;
const ruido = d => Math.sin(d * .045) * .5 + Math.sin(d * .13 + 1.7) * .3 + Math.sin(d * .37 + 4.1) * .2;
function cavar(a, b, k = 1) {
  const L = Math.hypot(b[0] - a[0], b[1] - a[1]); if (L < .3) return;
  const ux = (b[0] - a[0]) / L, uy = (b[1] - a[1]) / L, n = Math.max(1, Math.ceil(L / 1.5));
  for (let i = 1; i <= n; i++) { const x = a[0] + (b[0] - a[0]) * i / n, y = a[1] + (b[1] - a[1]) * i / n; percurso += L / n;
    carimbo(x, y, ux, uy, 3.2 * fundura * k * (.8 + .2 * ruido(percurso)), 7 * k * (.88 + .14 * ruido(percurso * 1.6 + 40))); }
}
let mapaSujo = true;
function descarregar() {
  if (!D) return; const r = D; D = null; assentar(r, 3);
  const w = r[2] - r[0], hh = r[3] - r[1]; if (w <= 0 || hh <= 0) return;
  for (let j = r[1]; j < r[3]; j++) for (let i = r[0]; i < r[2]; i++) { const k = j * GW + i, v = 128 + hf[k] * 22; hb[k] = v < 0 ? 0 : v > 255 ? 255 : v; }
  if (!gl) return;
  const sub = new Uint8Array(w * hh); for (let j = 0; j < hh; j++) sub.set(hb.subarray((r[1] + j) * GW + r[0], (r[1] + j) * GW + r[0] + w), j * w);
  gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, texMapa); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.texSubImage2D(gl.TEXTURE_2D, 0, r[0], r[1], w, hh, gl.LUMINANCE, gl.UNSIGNED_BYTE, sub); mapaSujo = true;
}

// ---------- WebGL: the painting lit by the height map, and the stones turning around their base
let gl = null, texMapa, uPedras;
function iniciarGL() {
  try { gl = glc.getContext('webgl', { premultipliedAlpha: false, antialias: false, preserveDrawingBuffer: true }); } catch (e) {}
  if (!gl) return false;
  const vs = `attribute vec2 p;varying vec2 uv;void main(){uv=vec2(p.x*.5+.5,.5-p.y*.5);gl_Position=vec4(p,0.,1.);}`;
  const fs = `precision mediump float;varying vec2 uv;uniform sampler2D base,hm;uniform vec2 px;uniform vec4 rk[3];uniform float noite;
  float T(vec2 q){return texture2D(hm,q).r;}
  float H(vec2 q){vec2 o=px*3.5;return (T(q)*4.+T(q+vec2(o.x,0.))+T(q-vec2(o.x,0.))+T(q+vec2(0.,o.y))+T(q-vec2(0.,o.y))+(T(q+o)+T(q-o)+T(q+vec2(o.x,-o.y))+T(q-vec2(o.x,-o.y)))*.5)/10.-.5;}
  void main(){
    vec2 P=uv/px;
    for(int i=0;i<3;i++){vec4 r=rk[i];if(r.z<=0.||r.w==0.)continue;
      float d=distance(P,r.xy);float w=1.-smoothstep(r.z*.9,r.z*1.3,d);
      vec2 piv=r.xy+vec2(0.,r.z*.92);float a=-r.w*w;float c=cos(a),s=sin(a);vec2 q=P-piv;P=piv+vec2(c*q.x-s*q.y,s*q.x+c*q.y);}
    vec2 u=P*px;
    float h=H(u);
    float dx=(H(u+vec2(px.x*2.,0.))-H(u-vec2(px.x*2.,0.)))*.25,dy=(H(u+vec2(0.,px.y*2.))-H(u-vec2(0.,px.y*2.)))*.25;
    vec2 g=vec2(dx,dy);
    vec3 c=texture2D(base,u+g*px*-60.).rgb;
    vec3 L=normalize(vec3(-.55,-.7,.55));vec3 n=normalize(vec3(-g*30.,1.));
    c*=1.+(dot(n,L)-L.z)*mix(.55,.8,noite);
    c=mix(c,c*vec3(.93,.9,.86),clamp(-h*1.3,0.,.3));
    c+=mix(vec3(.05,.045,.035),vec3(.03,.035,.05),noite)*clamp(h*2.,0.,1.);
    gl_FragColor=vec4(c,1.);}`;
  const sh = (t, src) => { const o = gl.createShader(t); gl.shaderSource(o, src); gl.compileShader(o); if (!gl.getShaderParameter(o, gl.COMPILE_STATUS)) throw gl.getShaderInfoLog(o); return o; };
  let prog;
  try { prog = gl.createProgram(); gl.attachShader(prog, sh(gl.VERTEX_SHADER, vs)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, fs)); gl.linkProgram(prog); }
  catch (e) { console.warn(e); gl = null; return false; }
  gl.useProgram(prog);
  const buf = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, buf); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
  const loc = gl.getAttribLocation(prog, 'p'); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
  const tex = (unit, src) => { const t = gl.createTexture(); gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    if (src) gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, src); return t; };
  tex(0, base); texMapa = tex(1, null); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.LUMINANCE, GW, GH, 0, gl.LUMINANCE, gl.UNSIGNED_BYTE, hb);
  gl.uniform1i(gl.getUniformLocation(prog, 'base'), 0); gl.uniform1i(gl.getUniformLocation(prog, 'hm'), 1);
  gl.uniform2f(gl.getUniformLocation(prog, 'px'), 1 / W, 1 / H);
  gl.uniform1f(gl.getUniformLocation(prog, 'noite'), nome === 'noite' ? 1 : 0);
  uPedras = gl.getUniformLocation(prog, 'rk');
  medirGL(); addEventListener('resize', medirGL);
  return true;
}
function medirGL() { const k = Math.min(2, S * (devicePixelRatio || 1)); glc.width = Math.round(W * k); glc.height = Math.round(H * k); if (gl) gl.viewport(0, 0, glc.width, glc.height); mapaSujo = true; }
// Damped wobble: "tuk", back, a smaller "tuk", stop.
const angulo = (t, amp) => t < 0 || t > 1.6 ? 0 : amp * Math.sin(t * 2 * Math.PI / .5) * Math.exp(-t * 2.6);
function desenharGL(agora) {
  descarregar();
  let mexendo = false; const v = new Float32Array(12);
  pedras.forEach((p, i) => { const [x, y, r] = cena.pedras[i]; let a = 0;
    if (p.t >= 0) { const t = (agora - p.t) / 1000; a = angulo(t, p.amp); if (t > 1.6) p.t = -1; else mexendo = true; }
    v.set([x, y, r, a], i * 4); });
  if (!mapaSujo && !mexendo && !desenharGL.mexia) return;
  desenharGL.mexia = mexendo; mapaSujo = false;
  gl.uniform4fv(uPedras, v); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
}

// ---------- sound (starts after the first touch: a browser rule). Off until the visitor turns it on.
let AC = null, mestre, ganhoAreia, somLigado = false, ruidoBuf;
function iniciarAudio() {
  if (AC) return;
  try { AC = new (window.AudioContext || window.webkitAudioContext)(); } catch (e) { return; }
  mestre = AC.createGain(); mestre.gain.value = somLigado ? 1 : 0; mestre.connect(AC.destination);
  const len = AC.sampleRate * 2; ruidoBuf = AC.createBuffer(1, len, AC.sampleRate); const d = ruidoBuf.getChannelData(0);
  let b0 = 0, b1 = 0, b2 = 0; for (let i = 0; i < len; i++) { const w = Math.random() * 2 - 1; b0 = .99765 * b0 + w * .099; b1 = .963 * b1 + w * .2965; b2 = .57 * b2 + w * 1.0526; d[i] = (b0 + b1 + b2 + w * .1848) * .2; }
  const src = AC.createBufferSource(); src.buffer = ruidoBuf; src.loop = true;
  const bp = AC.createBiquadFilter(); bp.type = 'bandpass'; bp.frequency.value = 2200; bp.Q.value = .7;
  const hp = AC.createBiquadFilter(); hp.type = 'highpass'; hp.frequency.value = 600;
  ganhoAreia = AC.createGain(); ganhoAreia.gain.value = 0; src.connect(bp).connect(hp).connect(ganhoAreia).connect(mestre); src.start();
  const ar = AC.createBufferSource(); ar.buffer = ruidoBuf; ar.loop = true; ar.playbackRate.value = .5;
  const lp = AC.createBiquadFilter(); lp.type = 'lowpass'; lp.frequency.value = 380; const ag = AC.createGain(); ag.gain.value = .05;
  ar.connect(lp).connect(ag).connect(mestre); ar.start();
}
function graos(v) {
  if (!AC || !somLigado || Math.random() > .35) return;
  const s = AC.createBufferSource(); s.buffer = ruidoBuf; const f = AC.createBiquadFilter(); f.type = 'highpass'; f.frequency.value = 3500 + Math.random() * 2500;
  const g = AC.createGain(), t = AC.currentTime; g.gain.setValueAtTime(.0001, t); g.gain.exponentialRampToValueAtTime(.05 * v + .01, t + .004); g.gain.exponentialRampToValueAtTime(.0001, t + .03 + Math.random() * .03);
  s.connect(f).connect(g).connect(mestre); s.start(t, Math.random() * 1.5, .08);
}
function toc(t, vol, tom) {
  const o = AC.createOscillator(), g = AC.createGain(); o.frequency.setValueAtTime(tom, t); o.frequency.exponentialRampToValueAtTime(tom * .5, t + .09);
  g.gain.setValueAtTime(.0001, t); g.gain.exponentialRampToValueAtTime(vol, t + .004); g.gain.exponentialRampToValueAtTime(.0001, t + .16); o.connect(g).connect(mestre); o.start(t); o.stop(t + .2);
  const s = AC.createBufferSource(); s.buffer = ruidoBuf; const f = AC.createBiquadFilter(); f.type = 'bandpass'; f.frequency.value = tom * 6; f.Q.value = 1.5;
  const g2 = AC.createGain(); g2.gain.setValueAtTime(vol * .9, t); g2.gain.exponentialRampToValueAtTime(.0001, t + .05); s.connect(f).connect(g2).connect(mestre); s.start(t, Math.random(), .06);
}
function varrer() {
  if (!AC || !somLigado) return; const t = AC.currentTime;
  const s = AC.createBufferSource(); s.buffer = ruidoBuf; const f = AC.createBiquadFilter(); f.type = 'bandpass'; f.Q.value = .9;
  f.frequency.setValueAtTime(900, t); f.frequency.exponentialRampToValueAtTime(3200, t + 1.1);
  const g = AC.createGain(); g.gain.setValueAtTime(.0001, t); g.gain.exponentialRampToValueAtTime(.32, t + .35); g.gain.exponentialRampToValueAtTime(.0001, t + 1.5);
  s.connect(f).connect(g).connect(mestre); s.start(t, 0, 1.6);
}
somBtn.addEventListener('click', () => {
  iniciarAudio(); if (!AC) return; AC.resume();
  somLigado = !somLigado; somBtn.classList.toggle('on', somLigado); somBtn.setAttribute('aria-pressed', somLigado);
  somBtn.querySelector('use').setAttribute('href', somLigado ? '#i-volume' : '#i-volume-off');
  mestre.gain.setTargetAtTime(somLigado ? 1 : 0, AC.currentTime, .1);
});

// ---------- mouse or finger on the sand: no click needed, the trail stays
let ultimo = null, suave = null, tUltimo = 0, vel = 0, escondida = false;
function seguir(e) {
  for (const ev of e.getCoalescedEvents ? e.getCoalescedEvents() : [e]) {
    const q = noPalco(ev);
    if (!naAreia(q)) { ultimo = null; suave = null; continue; }
    if (!ultimo) { ultimo = q; suave = q; tUltimo = performance.now(); continue; }
    const L = Math.hypot(q[0] - ultimo[0], q[1] - ultimo[1]); if (L < 1) continue;
    const agora = performance.now(), dt = Math.max(8, agora - tUltimo); vel = vel * .7 + L / dt * .3; tUltimo = agora; ultimo = q;
    const ns = [suave[0] + (q[0] - suave[0]) * .42, suave[1] + (q[1] - suave[1]) * .42];
    fundura = Math.max(.6, Math.min(1.1, 1.15 - vel * .3)); cavar(suave, ns); suave = ns;
  }
  const dentro = !!ultimo; areia.classList.toggle('dentro', dentro);
  if (AC && somLigado && dentro) { ganhoAreia.gain.setTargetAtTime(Math.min(1, vel * 1.3) * .45, AC.currentTime, .04); graos(Math.min(1, vel)); }
  if (!escondida && dentro) { escondida = true; dica.style.opacity = 0; }
}
areia.addEventListener('pointermove', seguir);
// On touch, only a gesture that starts inside the sand digs; outside it the page scrolls as usual.
areia.addEventListener('pointerdown', e => { const q = noPalco(e); if (naAreia(q)) { areia.classList.add('tocando'); ultimo = q; suave = q; tUltimo = performance.now(); if (e.pointerType !== 'mouse') carimbo(q[0], q[1], 0, 0, 1.8, 7); } });
const soltar = () => { ultimo = null; suave = null; areia.classList.remove('tocando'); areia.classList.remove('dentro'); if (ganhoAreia) ganhoAreia.gain.setTargetAtTime(0, AC.currentTime, .08); };
areia.addEventListener('pointerleave', soltar); areia.addEventListener('pointerup', e => { if (e.pointerType !== 'mouse') soltar(); }); areia.addEventListener('pointercancel', soltar);
setInterval(() => { vel *= .75; if (ganhoAreia && AC) ganhoAreia.gain.setTargetAtTime(ultimo ? Math.min(1, vel * 1.3) * .45 : 0, AC.currentTime, .06); }, 70);

// ---------- smoothing: a soft sweep leaves the sand smooth again
let varreX = null;
alisar.addEventListener('click', () => {
  if (varreX !== null) return; alisar.classList.remove('gira'); void alisar.offsetWidth; alisar.classList.add('gira');
  varrer(); varreX = 240;
});
function passoVarrida(dt) {
  if (varreX === null) return;
  const a = Math.max(0, (varreX - 90) / G | 0), b = Math.min(GW, (varreX / G) | 0);
  for (let j = 0; j < GH; j++) { const row = j * GW; for (let i = 0; i < b; i++) { if (i < a) hf[row + i] = 0; else hf[row + i] *= .5 + .5 * (i - a) / (b - a || 1); } }
  sujar(0, 0, b + 1, GH);
  varreX += dt * 900; if (varreX > 1200) { hf.fill(0); sujar(0, 0, GW, GH); varreX = null; }
}

// ---------- the stone wobbles, "tuk tuk", and the pebbles answer
const aneis = [];
function balancar(i, atraso = 0) { setTimeout(() => { pedras[i].t = performance.now(); }, atraso); }
pedras.forEach((p, i) => p.botao.addEventListener('click', () => {
  balancar(i);
  if (AC && somLigado) { const t = AC.currentTime + .02; if (i === 0) { toc(t, .5, 150); toc(t + .26, .32, 130); } else toc(t, .15, 320); }
  if (i === 0) {
    const [x, y] = cena.pedras[0]; aneis.push({ x, y: y + 18, t: 0 });
    for (let k = 1; k < pedras.length; k++) { balancar(k, 380 + k * 140); if (AC && somLigado) setTimeout(() => toc(AC.currentTime, .12, 300 + k * 60), 380 + k * 140); }
  }
}));

// ---------- effects layer: rings on the moss when the stone wobbles
const FK = Math.min(2, Math.max(1, S * (devicePixelRatio || 1))); fx.width = W * FK; fx.height = H * FK; const fc = fx.getContext('2d'); fc.scale(FK, FK);
let tQuadro = 0, visivel = true;
new IntersectionObserver(([e]) => { visivel = e.isIntersecting; }).observe(heroi);
function quadro(t) {
  requestAnimationFrame(quadro);
  if (!visivel || document.hidden) { tQuadro = t; return; }
  const bruto = (t - (tQuadro || t)) / 1000, dt = Math.min(.05, bruto); tQuadro = t;
  passoVarrida(bruto);
  if (gl) desenharGL(t);
  fc.clearRect(0, 0, W, H);
  for (let i = aneis.length - 1; i >= 0; i--) { const g = aneis[i]; g.t += dt; const k = g.t / 1.6; if (k >= 1) { aneis.splice(i, 1); continue; }
    fc.strokeStyle = nome === 'noite' ? `rgba(220,228,240,${.35 * (1 - k)})` : `rgba(255,250,236,${.5 * (1 - k)})`; fc.lineWidth = 1.4;
    fc.beginPath(); fc.ellipse(g.x, g.y, 30 + k * 70, (30 + k * 70) * .55, 0, 0, 6.28); fc.stroke(); }

}

// ---------- light parallax
let alvoX = 0, alvoY = 0;
heroi.addEventListener('pointermove', e => { if (reduzir || retrato || e.pointerType !== 'mouse') return; const r = heroi.getBoundingClientRect(); alvoX = ((e.clientX - r.left) / r.width - .5) * -10; alvoY = ((e.clientY - r.top) / r.height - .5) * -6; });
(function paralaxe() { if (Math.abs(alvoX - px) + Math.abs(alvoY - py) > .01) { px += (alvoX - px) * .04; py += (alvoY - py) * .04; posicionar(); } requestAnimationFrame(paralaxe); })();

function comecar() {
  if (iniciarGL()) glc.classList.add('on'); else glc.remove();
  document.body.classList.add('pronto'); requestAnimationFrame(quadro);
}
base.complete && base.naturalWidth ? requestAnimationFrame(comecar) : base.addEventListener('load', comecar, { once: true });
})();

// ---------- the brushed stone: turns with the scroll to show 静み and peeks over the download card
(() => {
const secao = document.getElementById('nome'), giroC = document.getElementById('pedra-giro'), espiaC = document.getElementById('pedra-espia');
if (!secao || !giroC) return;
const parado = matchMedia('(prefers-reduced-motion: reduce)').matches;
const lim = x => Math.min(1, Math.max(0, x)), suave = x => x * x * (3 - 2 * x);
const temGL2 = (() => { try { const g = document.createElement('canvas').getContext('webgl2'); g && g.getExtension('WEBGL_lose_context')?.loseContext(); return !!g; } catch (e) { return false; } })();
// without WebGL2: the same paintings, still
function reserva(c, src, w, h, cls) { if (!c) return; const i = new Image(w, h); i.src = src; i.alt = c.getAttribute('aria-label') || ''; if (c.dataset.ta) i.dataset.ta = c.dataset.ta; i.decoding = 'async'; i.loading = 'lazy'; if (cls) i.className = cls; c.replaceWith(i); }
const semPedra = () => { reserva(giroC, '/pedra/assets/costas-kanji.webp', 1600, 1080); secao.classList.add('estatico'); reserva(espiaC, '/pedra/assets/so-pedra-frente.webp', 1200, 1000, 'espia-img'); };
if (!temGL2 || typeof criarPedra !== 'function') { semPedra(); return; }
if (parado) secao.classList.add('estatico');
let pedido = null; const dados = () => pedido || (pedido = fetch('/pedra/pedra.json').then(r => r.json()));
const perto = (el, fn, margem = '100% 0px') => { const o = new IntersectionObserver(([e]) => { if (e.isIntersecting) { o.disconnect(); fn(); } }, { rootMargin: margem }); o.observe(el); };

// turn: first the strokes appear, then the stone turns and shows the name. It follows the scroll and stops when it catches up.
perto(secao, () => dados().then(d => {
  const p = criarPedra(giroC, d); if (!p) { semPedra(); return; }
  const pinta = k => p.desenhar({ pintura: .04 + .96 * lim(k / .42), giro: 180 * suave(lim((k - .52) / .36)) });
  if (parado) { pinta(1); return; }
  const topo = () => document.querySelector('.topo').offsetHeight;
  const alvo = () => { const r = secao.getBoundingClientRect(), t = topo(); return lim((t - r.top) / Math.max(1, r.height - (innerHeight - t))); };
  let k, raf = 0;
  const passo = () => { raf = 0; const a = alvo(); if (k === undefined) k = a; else k += (a - k) * .16; if (Math.abs(a - k) < .0008) k = a; else raf = requestAnimationFrame(passo); pinta(k); };
  const pede = () => { raf ||= requestAnimationFrame(passo); };
  addEventListener('scroll', pede, { passive: true }); addEventListener('resize', pede); pede();
}).catch(semPedra));

// peek: once, when the download card comes into view
if (espiaC) perto(espiaC.parentElement, () => dados().then(d => {
  const e = criarPedra(espiaC, d); if (!e) { reserva(espiaC, '/pedra/assets/so-pedra-frente.webp', 1200, 1000, 'espia-img'); return; }
  const pose = k => e.desenhar({ partes: { areia: false, musgo: false }, zoom: 1.5, y: -2.3 + 1.4 * k, rolar: 14 * (1 - k) });
  if (parado) { pose(1); return; }
  pose(0);
  new IntersectionObserver(([x], o) => { if (!x.isIntersecting) return; o.disconnect();
    const t0 = performance.now() + 250, f = t => { const u = lim((t - t0) / 650); pose(1 + 2.2 * (u - 1) ** 3 + 1.2 * (u - 1) ** 2); if (u < 1) requestAnimationFrame(f); }; requestAnimationFrame(f);
  }, { threshold: .8 }).observe(espiaC.closest('.caixa'));
}).catch(() => reserva(espiaC, '/pedra/assets/so-pedra-frente.webp', 1200, 1000, 'espia-img')), '600px 0px');
})();

// ---------- sand trail: links one section to the next. It passes beside each title with a loop, like a rake around a stone.
(() => {
const main = document.getElementById('conteudo'), svg = document.querySelector('.trilha'); if (!main || !svg) return;
const linha = svg.querySelector('.trilha-linha'), sombra = svg.querySelector('.trilha-sombra');
const parado = matchMedia('(prefers-reduced-motion: reduce)').matches;
let marcos = [], total = 0, ligado = false;
const rnd = (i, k) => { const x = Math.sin(i * 91.7 + k * 13.3) * 43758.5453; return x - Math.floor(x) - .5; };
function montar() {
  const mr = main.getBoundingClientRect(), top0 = mr.top + scrollY, miolo = main.querySelector('.miolo');
  const esq = miolo ? miolo.getBoundingClientRect().left - mr.left : 0;
  ligado = esq >= 96; svg.classList.toggle('on', ligado); if (!ligado) return;
  const x0 = esq / 2, pts = [];
  main.querySelectorAll(':scope > section').forEach(s => {
    const alvo = s.id === 'nome' ? null : s.querySelector('.rotulo, h2');
    const y = (alvo ? alvo.getBoundingClientRect().top + scrollY : s.getBoundingClientRect().top + scrollY + innerHeight * .4) - top0 + 10;
    pts.push(y);
  });
  // a small loop at each mark, soft curves between them
  let d = `M ${x0} ${Math.max(0, pts[0] - 120)}`, segs = [];
  const tmp = document.createElementNS('http://www.w3.org/2000/svg', 'path'); svg.appendChild(tmp);
  const medir = s => { tmp.setAttribute('d', s); return tmp.getTotalLength(); };
  let acum = 0, prevY = Math.max(0, pts[0] - 120);
  marcos = [{ y: prevY, l: 0 }];
  pts.forEach((y, i) => {
    const r = 11 + 3 * rnd(i, 1), lado = i % 2 ? 1 : -1, sw = 22 * lado + 6 * rnd(i, 2);
    const ida = ` C ${x0 + sw} ${prevY + (y - r - prevY) * .35}, ${x0 - sw} ${prevY + (y - r - prevY) * .7}, ${x0} ${y - r}`;
    const volta = ` A ${r} ${r} 0 1 ${lado > 0 ? 1 : 0} ${x0 + .01} ${y - r + .4}`;
    acum += medir(`M ${x0} ${prevY}` + ida); marcos.push({ y: y - r, l: acum });
    acum += medir(`M ${x0} ${y - r}` + volta); marcos.push({ y: y + r, l: acum });
    d += ida + volta; prevY = y - r;
  });
  tmp.remove();
  linha.setAttribute('d', d); sombra.setAttribute('d', d);
  total = linha.getTotalLength();
  [linha, sombra].forEach(p => { p.style.strokeDasharray = `${total} ${total}`; });
  desenhar();
}
function desenhar() {
  if (!ligado) return;
  if (parado) { [linha, sombra].forEach(p => p.style.strokeDashoffset = 0); return; }
  const mr = main.getBoundingClientRect(), y = innerHeight * .62 - mr.top;
  let l = 0;
  for (let i = 1; i < marcos.length; i++) { const a = marcos[i - 1], b = marcos[i]; if (y <= a.y) break; l = y >= b.y ? b.l : a.l + (b.l - a.l) * (y - a.y) / Math.max(1, b.y - a.y); }
  if (y > marcos[marcos.length - 1].y) l = total;
  [linha, sombra].forEach(p => p.style.strokeDashoffset = total - l);
}
let raf = 0; const pede = () => { raf ||= requestAnimationFrame(() => { raf = 0; desenhar(); }); };
addEventListener('scroll', pede, { passive: true });
let rt; addEventListener('resize', () => { clearTimeout(rt); rt = setTimeout(montar, 150); });
addEventListener('load', montar); document.fonts && document.fonts.ready.then(montar); montar();
new ResizeObserver(() => { clearTimeout(rt); rt = setTimeout(montar, 150); }).observe(main);
})();

// ---------- questions: open and close with an animated height; without JS or with reduced motion, the native <details>
(() => {
const calmo = matchMedia('(prefers-reduced-motion: reduce)').matches;
for (const d of document.querySelectorAll('.faq details, details.primeira')) {
  const sm = d.querySelector('summary'), r = d.querySelector('.resp'); if (!sm || !r) continue;
  if (d.open) d.classList.add('aberto');
  let anim = null;
  sm.addEventListener('pointerdown', () => sm.classList.add('ponteiro'));
  sm.addEventListener('keydown', () => sm.classList.remove('ponteiro'));
  sm.addEventListener('click', e => {
    if (calmo || !r.animate) { requestAnimationFrame(() => d.classList.toggle('aberto', d.open)); return; }
    e.preventDefault();
    const altura = r.getBoundingClientRect().height; if (anim) { anim.cancel(); anim = null; }
    if (!d.classList.contains('aberto')) {
      d.open = true; d.classList.add('aberto');
      anim = r.animate([{ height: altura + 'px' }, { height: r.scrollHeight + 'px' }], { duration: 420, easing: 'cubic-bezier(.3,.6,.2,1)' });
      anim.onfinish = () => { anim = null; };
    } else {
      d.classList.remove('aberto');
      anim = r.animate([{ height: altura + 'px' }, { height: '0px' }], { duration: 300, easing: 'cubic-bezier(.4,0,.6,1)' });
      anim.onfinish = () => { anim = null; d.open = false; };
    }
  });
}
})();
