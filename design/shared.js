/* 세 시안이 함께 쓰는 예시 데이터, 동작, 화면 조각. 실제 휴대폰이나 파일에는 접근하지 않는다. */
const SCENES = ['처음 연결', '폴더 둘러보기', '끌어다 넣기', '연결 끊김', 'AI 제어'];
const HINTS = [
  '휴대폰 그림에서 강조된 항목을 차례로 눌러 보세요.',
  '폴더는 두 번 누르고, 파일은 오른쪽 단추로 눌러 보세요. Enter는 이름 바꾸기, 스페이스 바는 훑어보기입니다.',
  '「수업 준비」의 파일을 휴대폰 쪽으로 끌어다 놓으세요. ⌘A, ⌘C 다음 휴대폰 쪽에서 ⌘V도 됩니다.',
  '전송 중에 「케이블 뽑기」를 누르고, 다시 꽂은 뒤 이어서 보내 보세요.',
  'AI 대화 창에서 「보내기」를 누르세요. 삭제 전에 확인을 받습니다.',
];
const DEVICE = '예시폰';
const FREE_GB = 84.6, TOTAL_GB = 256;

/* ---------- 아이콘: 이 시안을 위해 직접 그린 선 그림 ---------- */
const PATHS = {
  folder: '<path d="M3 7.5A1.5 1.5 0 0 1 4.5 6h4l2 2.2h9A1.5 1.5 0 0 1 21 9.7v7.8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5z"/>',
  doc: '<path d="M6 3.5h8l4 4v13H6zM14 3.5v4h4M9 12h6M9 15.5h6"/>',
  image: '<rect x="3.5" y="5" width="17" height="14" rx="1.5"/><circle cx="8.5" cy="9.5" r="1.5"/><path d="m4 17 5-4.5 3.5 3 3-2.5 5 4"/>',
  video: '<rect x="3.5" y="5" width="17" height="14" rx="1.5"/><path d="m10 9 5 3-5 3z"/>',
  audio: '<path d="M9 17.5V6l10-2v11.5"/><circle cx="6.5" cy="17.5" r="2.5"/><circle cx="16.5" cy="15.5" r="2.5"/>',
  phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M10.5 18.5h3"/>',
  mac: '<rect x="4.5" y="5" width="15" height="10" rx="1.5"/><path d="M2.5 18.5h19"/>',
  eject: '<path d="m12 5 7 8H5zM5 18h14"/>',
  gear: '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
  back: '<path d="m14.5 5-7 7 7 7"/>',
  list: '<path d="M8.5 6.5H20M8.5 12H20M8.5 17.5H20M4 6.5h.5M4 12h.5M4 17.5h.5"/>',
  grid: '<rect x="4.5" y="4.5" width="6" height="6" rx="1"/><rect x="13.5" y="4.5" width="6" height="6" rx="1"/><rect x="4.5" y="13.5" width="6" height="6" rx="1"/><rect x="13.5" y="13.5" width="6" height="6" rx="1"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  more: '<path d="M6 12h.01M12 12h.01M18 12h.01" stroke-width="3"/>',
  warn: '<path d="M12 4 2.5 20h19zM12 10v4.5M12 17.2v.1"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7"/>',
  close: '<path d="m6 6 12 12M18 6 6 18"/>',
  cable: '<path d="M8 3v4M12 3v4M6 7h8v4a4 4 0 0 1-8 0zM10 15v2a4 4 0 0 0 8 0v-3"/>',
};
const icon = (name, cls = '') => `<svg class="i ${cls}" viewBox="0 0 24 24" aria-hidden="true">${PATHS[name]}</svg>`;
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

/* ---------- 예시 파일 ---------- */
const KINDS = { pdf: ['doc', 'PDF 문서'], xlsx: ['doc', '스프레드시트'], jpg: ['image', '사진'], mp4: ['video', '동영상'], m4a: ['audio', '녹음'] };
const dir = (name, ...children) => ({ name, date: '12월 20일', children });
const file = (name, mb, date = '12월 22일') => ({ name, mb, date });
const seed = () => ({
  mac: dir('예시 맥',
    dir('수업 준비', file('예시 강의 녹화.mp4', 1840), file('예시 강의안 1강.pdf', 12), file('예시 강의안 2강.pdf', 15), file('예시 음원.m4a', 48)),
    dir('다운로드', file('예시 설명서.pdf', 6))),
  phone: dir(DEVICE,
    dir('DCIM', dir('Camera', ...[1, 2, 3, 4, 5, 6].map((n) => file(`예시 사진 0${n}.jpg`, 3 + n, `12월 ${10 + n}일`)), file('예시 영상.mp4', 210))),
    dir('Download', file('예시 안내문.pdf', 2), file('예시 표.xlsx', 1)),
    dir('Music', file('예시 노래.m4a', 9)),
    dir('녹음', file('예시 녹음 1월.m4a', 31, '1월 8일'), file('예시 녹음 2월.m4a', 28, '2월 11일'), file('예시 녹음 3월.m4a', 35, '3월 5일'), file('예시 녹음 12월.m4a', 22, '12월 18일')),
    dir('수업자료', file('예시 강의안 1강.pdf', 11, '11월 30일'))),
});
const iconOf = (node) => (node.children ? 'folder' : KINDS[node.name.split('.').pop()]?.[0] || 'doc');
const kindOf = (node) => (node.children ? '폴더' : KINDS[node.name.split('.').pop()]?.[1] || '문서');
const sizeOf = (node) => (node.children ? node.children.reduce((sum, c) => sum + sizeOf(c), 0) : node.mb);
const mb = (n) => (n >= 1000 ? `${(n / 1000).toFixed(1)}GB` : `${Math.round(n)}MB`);

/* ---------- 상태 ---------- */
let S, VARIANT, timer, aiTimer;
const params = new URLSearchParams(location.search);
let theme = params.get('theme') || 'system';

function reset(scene) {
  clearInterval(timer); clearTimeout(aiTimer);
  const twoPane = scene === 2 || scene === 3;
  S = {
    scene, fs: seed(), connected: scene > 0, step: 0, denied: false, ejected: false,
    path: { mac: ['수업 준비'], phone: twoPane || scene === 4 ? ['수업자료'] : [] },
    sel: { mac: [], phone: [] }, active: scene === 2 ? 'mac' : 'phone', view: scene === 1 ? 'grid' : 'list',
    clip: null, rename: null, menu: null, sheet: null, job: null, ai: 'idle', approval: null,
    tab: ['device', 'device', 'transfer', 'transfer', 'ai'][scene], popover: true, message: '',
    settings: { login: true, ai: true },
    log: [{ who: 'AI', text: '「Download」 폴더 보기', time: '오늘 10:12' }, { who: '나', text: '예시 노래.m4a 넣기 완료', time: '어제 18:40' }],
  };
  if (scene === 3) {
    startCopy('phone', folder('mac').children, 'both');
    const [first, second] = S.job.items;
    second.done = second.size; finishItem(second); first.done = first.size * 0.3;
  }
  render();
}
const folder = (pane, path = S.path[pane]) => path.reduce((node, name) => node.children.find((c) => c.name === name) || node, S.fs[pane]);
const chosen = (pane) => folder(pane).children.filter((c) => S.sel[pane].includes(c.name));
const log = (who, text) => S.log.unshift({ who, text, time: '방금' });
const running = () => S.job?.state === 'run';

/* ---------- 전송 흉내 ---------- */
function requestCopy(to, nodes) {
  if (!nodes.length) return;
  if (!S.connected) { S.message = '휴대폰이 연결되어 있지 않습니다.'; return render(); }
  const names = folder(to).children.map((c) => c.name);
  const same = nodes.filter((n) => names.includes(n.name)).map((n) => n.name);
  if (same.length) { S.sheet = { type: 'conflict', to, nodes, same }; return render(); }
  startCopy(to, nodes, 'replace'); render();
}
function freeName(name, taken) {
  const dot = name.lastIndexOf('.');
  const [base, ext] = dot > 0 ? [name.slice(0, dot), name.slice(dot)] : [name, ''];
  let n = 2;
  while (taken.includes(`${base} ${n}${ext}`)) n += 1;
  return `${base} ${n}${ext}`;
}
function startCopy(to, nodes, onSame, who = '나') {
  const dest = folder(to);
  const taken = dest.children.map((c) => c.name);
  const items = nodes
    .filter((n) => onSame !== 'skip' || !taken.includes(n.name))
    .map((n) => {
      const name = onSame === 'both' && taken.includes(n.name) ? freeName(n.name, taken) : n.name;
      return { node: { ...structuredClone(n), name }, name, dest, size: sizeOf(n), done: 0, state: 'wait' };
    });
  if (!items.length) return;
  S.job = running() ? { ...S.job, items: [...S.job.items, ...items] } : { to, who, items, state: 'run' };
  S.message = ''; S.ejected = false;
  runJob();
}
function runJob() {
  clearInterval(timer);
  S.job.state = 'run';
  timer = setInterval(() => {
    const item = S.job.items.find((i) => i.state === 'run' || i.state === 'wait');
    if (!item) return endJob();
    const total = S.job.items.reduce((sum, i) => sum + i.size, 0);
    const starting = item.state === 'wait';
    item.state = 'run';
    item.done = Math.min(item.size, item.done + total / 90);
    if (item.done >= item.size) finishItem(item);
    if (starting || item.state === 'done') render(); else paintProgress();
  }, 100);
}
function finishItem(item) {
  item.state = 'done';
  item.dest.children = [...item.dest.children.filter((c) => c.name !== item.name), item.node];
}
function endJob() {
  clearInterval(timer);
  const { who, to, items } = S.job;
  S.job.state = 'done';
  log(who, `${items.length}개 ${to === 'phone' ? '넣기' : '가져오기'} 완료`);
  if (who === 'AI') {
    S.ai = 'ask';
    S.approval = { path: ['녹음'], names: ['예시 녹음 1월.m4a', '예시 녹음 2월.m4a', '예시 녹음 3월.m4a'] };
    S.tab = 'ai'; S.popover = true;
  }
  render();
}
function stopJob(state) {
  clearInterval(timer);
  S.job.items.forEach((i) => { if (i.state === 'run' || i.state === 'wait') { i.state = state === 'fail' && i.state === 'run' ? 'fail' : 'stop'; i.done = 0; } });
  S.job.state = state;
}
const percent = () => {
  const total = S.job.items.reduce((s, i) => s + i.size, 0);
  return Math.round((S.job.items.reduce((s, i) => s + i.done, 0) / total) * 100);
};
/* 진행 중에는 화면 전체를 다시 그리지 않는다. 다시 그리면 끌기와 초점이 끊긴다. */
function paintProgress() {
  const all = percent();
  document.querySelectorAll('[data-bar]').forEach((el) => {
    const key = el.dataset.bar;
    const item = S.job.items.find((i) => i.name === key);
    el.style.setProperty('--p', key === '*' ? all : Math.round((item.done / item.size) * 100));
  });
  document.querySelectorAll('[data-pct]').forEach((el) => {
    const item = S.job.items.find((i) => i.name === el.dataset.pct);
    el.textContent = item ? `${mb(item.done)} / ${mb(item.size)}` : `${all}%`;
  });
}

/* ---------- 눌렀을 때 하는 일 ---------- */
const ACT = {
  scene: (v) => { history.replaceState(null, '', `?scene=${+v + 1}&theme=${theme}`); reset(+v); },
  theme: (v) => { theme = v; applyTheme(); render(); },
  step: () => { S.step += 1; S.denied = false; if (S.step === 4) { S.connected = true; log('나', `${DEVICE} 처음 연결`); } },
  deny: () => { S.denied = true; },
  retryAsk: () => { S.denied = false; },
  popover: () => { S.popover = !S.popover; },
  tab: (v) => { S.tab = v; },
  view: (v) => { S.view = v; },
  go: (v) => { const [pane, ...path] = v.split('/'); S.path[pane] = path; S.sel[pane] = []; S.active = pane; },
  up: (pane) => { S.path[pane].pop(); S.sel[pane] = []; },
  newFolder: (pane) => {
    const here = folder(pane), names = here.children.map((c) => c.name);
    const name = names.includes('새 폴더') ? freeName('새 폴더', names) : '새 폴더';
    here.children.push({ ...dir(name), date: '방금' }); S.sel[pane] = [name]; S.rename = { pane, name };
  },
  rename: (pane) => { if (S.sel[pane].length === 1) S.rename = { pane, name: S.sel[pane][0] }; },
  open: (pane) => { const [node] = chosen(pane); if (node?.children) { S.path[pane].push(node.name); S.sel[pane] = []; } else if (node) S.sheet = { type: 'look', node }; },
  look: (pane) => { const [node] = chosen(pane); if (node) S.sheet = { type: 'look', node }; },
  copy: (pane) => { S.clip = { pane, nodes: chosen(pane) }; S.message = `${S.clip.nodes.length}개를 복사했습니다.`; },
  paste: (pane) => { if (S.clip && S.clip.pane !== pane) requestCopy(pane, S.clip.nodes); },
  send: () => requestCopy('phone', S.sel.mac.length ? chosen('mac') : folder('mac').children),
  remove: (pane) => { if (S.sel[pane].length) S.sheet = { type: 'delete', pane, names: [...S.sel[pane]] }; },
  removeNow: () => { const { pane, names } = S.sheet; drop(folder(pane), names); log('나', `${names.length}개 삭제`); S.sel[pane] = []; S.sheet = null; },
  conflict: (mode) => { const { to, nodes } = S.sheet; S.sheet = null; startCopy(to, nodes, mode); },
  closeSheet: () => { S.sheet = null; },
  cancelJob: () => { stopJob('cancel'); log(S.job.who, '전송 취소'); if (S.job.who === 'AI') S.ai = 'stopped'; },
  pull: () => { if (running()) stopJob('fail'); S.connected = false; S.tab = 'transfer'; S.popover = true; log('기기', '연결 끊김'); },
  replug: () => { S.connected = true; S.ejected = false; },
  resume: () => { S.job.items.forEach((i) => { if (i.state !== 'done') i.state = 'wait'; }); runJob(); },
  drop: () => { S.job = null; },
  eject: () => { if (running()) S.sheet = { type: 'busy' }; else { S.connected = false; S.ejected = true; } },
  setting: (key) => { S.settings[key] = !S.settings[key]; },
  settings: () => { S.sheet = { type: 'settings' }; },
  runAi: () => {
    if (!S.settings.ai) { S.message = '설정에서 AI 제어를 허용해 주세요.'; return; }
    S.ai = 'put'; S.path.mac = ['수업 준비']; S.path.phone = ['수업자료'];
    aiTimer = setTimeout(() => { startCopy('phone', folder('mac').children.filter((n) => /2강|음원/.test(n.name)), 'both', 'AI'); render(); }, 700);
  },
  approve: () => { const { path, names } = S.approval; drop(folder('phone', path), names); log('AI', `「${path.join('/')}」에서 ${names.length}개 삭제 (사용자 확인)`); S.approval = null; S.ai = 'done'; },
  refuse: () => { log('AI', `삭제 요청 ${S.approval.names.length}개 거절됨`); S.approval = null; S.ai = 'refused'; },
};
const drop = (node, names) => { node.children = node.children.filter((c) => !names.includes(c.name)); };

/* ---------- 화면 조각 ---------- */
const btn = (act, label, { arg = '', cls = '', disabled = false } = {}) => `<button type="button" class="btn ${cls}" data-act="${act}" data-arg="${esc(arg)}" ${disabled ? 'disabled' : ''}>${label}</button>`;
const iconBtn = (act, name, label, { arg = '', on = null, disabled = false } = {}) => `<button type="button" class="icon-btn" data-act="${act}" data-arg="${esc(arg)}" aria-label="${label}" title="${label}" ${on === null ? '' : `aria-pressed="${on}"`} ${disabled ? 'disabled' : ''}>${icon(name)}</button>`;
const lights = '<span class="lights" aria-hidden="true"><i></i><i></i><i></i></span>';
const win = (cls, title, tools, body) => `<section class="win ${cls}" aria-label="${title}"><header class="win-bar">${lights}<strong>${title}</strong><span class="tools">${tools}</span></header>${body}</section>`;

/* 이 앱의 상징: 맥과 휴대폰을 잇는 선 하나로 연결, 진행, 끊김을 모두 보여 준다. */
function cable() {
  const [state, text] = S.ejected ? ['off', '꺼냈습니다. 케이블을 뽑으셔도 됩니다.']
    : !S.connected ? ['off', S.job?.state === 'fail' ? '전송 중에 연결이 끊겼습니다' : '연결되지 않음']
    : running() ? ['run', `${S.job.to === 'phone' ? '휴대폰으로 보내는 중' : '맥으로 가져오는 중'} <b data-pct="*">${percent()}%</b>`]
    : ['on', 'USB로 연결됨'];
  return `<div class="cable ${state}"><span>${icon('mac')}예시 맥</span><i data-bar="*" style="--p:${running() ? percent() : 100}"></i><span>${icon('phone')}${DEVICE}</span></div>
    <p class="cable-text" role="status">${text}</p>`;
}
function capacity() {
  if (!S.connected) return '';
  const free = FREE_GB + (sizeOf(seed().phone) - sizeOf(S.fs.phone)) / 1000;
  return `<div class="capacity"><div class="meter" style="--p:${100 - (free / TOTAL_GB) * 100}"></div><p><strong>${free.toFixed(1)}GB 남음</strong> <span>전체 ${TOTAL_GB}GB</span></p></div>`;
}
const device = () => cable() + capacity();
const ejectBtn = () => (S.connected ? btn('eject', `${icon('eject')}꺼내기`) : S.ejected ? btn('replug', '다시 연결') : '');

const STATES = { wait: '기다리는 중', done: '완료', fail: '중단됨. 처음부터 다시 보냅니다', stop: '보내지 않음' };
function transfers() {
  const job = S.job;
  if (!job) return '<p class="empty">진행 중인 전송이 없습니다. Finder에서 하듯 파일을 끌어다 놓으면 여기에 나타납니다.</p>';
  const left = job.items.filter((i) => i.state !== 'done').length;
  const notice = job.state === 'fail'
    ? `<div class="notice bad">${icon('warn')}<div><strong>${left}개를 보내지 못했습니다</strong><p>완료된 ${job.items.length - left}개는 휴대폰에 그대로 있습니다. ${S.connected ? '이어서 보내면 남은 파일만 보냅니다.' : '케이블을 다시 꽂으면 이어서 보낼 수 있습니다.'}</p></div></div>`
    : job.state === 'run' ? '<p class="warn-line">완료될 때까지 케이블을 뽑지 마세요.</p>' : '';
  const actions = job.state === 'run' ? btn('cancelJob', '전송 취소')
    : job.state === 'fail' ? btn('drop', '그만두기') + btn('resume', '이어서 보내기', { cls: 'primary', disabled: !S.connected })
    : btn('drop', '목록 지우기');
  return `${notice}<ul class="jobs">${job.items.map((i) => `<li class="${i.state}">${icon(i.state === 'done' ? 'check' : i.state === 'fail' ? 'warn' : iconOf(i.node))}<div><strong>${esc(i.name)}</strong>${
    i.state === 'run' ? `<div class="bar" data-bar="${esc(i.name)}" style="--p:${(i.done / i.size) * 100}"></div><span data-pct="${esc(i.name)}">${mb(i.done)} / ${mb(i.size)}</span>` : `<span>${STATES[i.state]}</span>`
  }</div></li>`).join('')}</ul><div class="actions">${actions}</div>`;
}
const activity = (limit = 9) => `<ul class="log">${S.log.slice(0, limit).map((l) => `<li><b class="${l.who === 'AI' ? 'who ai' : 'who'}">${l.who}</b><span>${esc(l.text)}</span><time>${l.time}</time></li>`).join('')}</ul>`;
const approval = () => (!S.approval ? '' : `<div class="approval" role="group" aria-label="AI 삭제 확인">
  <h3>AI가 파일 ${S.approval.names.length}개를 삭제하려고 합니다</h3>
  <p>${DEVICE}의 「${S.approval.path.join('/')}」 폴더입니다. 휴대폰에는 휴지통이 없어 되돌릴 수 없습니다.</p>
  <ul>${S.approval.names.map((n) => `<li>${icon('audio')}${esc(n)}</li>`).join('')}</ul>
  <div class="actions">${btn('refuse', '취소')}${btn('approve', `${S.approval.names.length}개 삭제`, { cls: 'danger' })}</div></div>`);
const settings = () => `<div class="settings">${[['login', '로그인할 때 열기'], ['ai', 'AI 제어 허용']].map(([k, label]) => `<label><span>${label}</span><input type="checkbox" role="switch" data-act="setting" data-arg="${k}" ${S.settings[k] ? 'checked' : ''}></label>`).join('')}
  <p>AI의 삭제와 덮어쓰기는 항상 확인받습니다. 끌 수 없습니다.</p></div>`;

/* ---------- 처음 연결 ---------- */
const STEPS = [
  ['USB 케이블로 연결', '데이터 전송이 되는 케이블을 써 주세요.'],
  ['개발자 옵션 켜기', '휴대폰 설정의 휴대전화 정보에서 「빌드 번호」를 7번 누릅니다.'],
  ['USB 디버깅 켜기', '설정의 개발자 옵션에서 「USB 디버깅」을 켭니다.'],
  ['이 컴퓨터 허용', '휴대폰에 뜬 질문에서 「허용」을 누릅니다.'],
];
function guide() {
  if (S.step === 4) return `<div class="notice good">${icon('check')}<div><strong>연결을 마쳤습니다</strong><p>다음부터는 케이블만 꽂으시면 됩니다.</p></div></div>`;
  return `<ol class="steps">${STEPS.map(([t, d], n) => `<li class="${n < S.step ? 'done' : n === S.step ? 'now' : ''}" ${n === S.step ? 'aria-current="step"' : ''}><span class="n">${n < S.step ? icon('check') : n + 1}</span><div><strong>${t}</strong>${n === S.step ? `<p>${d}</p>` : ''}</div></li>`).join('')}</ol>
    ${S.denied ? `<div class="notice bad">${icon('warn')}<div><strong>허용하지 않으셨습니다</strong><p>케이블을 다시 꽂으면 휴대폰이 다시 묻습니다.</p></div></div>` : ''}
    <p class="fine">USB 디버깅을 허용한 컴퓨터는 휴대폰의 파일과 설정을 다룰 수 있습니다. 본인 컴퓨터에서만 허용해 주세요.</p>`;
}
function phone() {
  const screen = [
    `<p class="ph-title">잠금 해제됨</p><p>케이블을 기다리고 있습니다.</p>${btn('step', '케이블 꽂기', { cls: 'primary' })}`,
    `<p class="ph-title">휴대전화 정보</p><p class="ph-row">모델 이름<span>${DEVICE}</span></p><button type="button" class="ph-row hot" data-act="step">빌드 번호<span>7번 누르기</span></button><p class="fine">시안에서는 한 번만 누르셔도 넘어갑니다.</p>`,
    '<p class="ph-title">개발자 옵션</p><p class="ph-row">화면 켜짐 유지<span>꺼짐</span></p><button type="button" class="ph-row hot" data-act="step">USB 디버깅<span>켜기</span></button>',
    S.denied ? `<p class="ph-title">연결 거부됨</p>${btn('retryAsk', '케이블 다시 꽂기', { cls: 'primary' })}`
      : `<div class="ph-ask"><p class="ph-title">USB 디버깅을 허용하시겠습니까?</p><p>이 컴퓨터: 예시 맥</p><label><input type="checkbox" checked> 이 컴퓨터에서 항상 허용</label><div class="actions">${btn('deny', '거부')}${btn('step', '허용', { cls: 'primary' })}</div></div>`,
    `<p class="ph-title">연결됨</p><p>예시 맥에서 파일을 볼 수 있습니다.</p>${icon('check', 'big')}`,
  ][S.step];
  return `<figure class="phone"><div class="screen">${screen}</div><figcaption>휴대폰 화면(예시)</figcaption></figure>`;
}

/* ---------- Finder처럼 쓰는 폴더 창 ---------- */
function rows(pane) {
  const here = folder(pane);
  const sending = S.job ? S.job.items.filter((i) => i.dest === here && ['run', 'wait'].includes(i.state)) : [];
  const nodes = [...here.children.filter((c) => !sending.some((i) => i.name === c.name)), ...sending.map((i) => i.node)].sort((a, b) => a.name.localeCompare(b.name, 'ko'));
  if (!nodes.length) return '<p class="empty">빈 폴더입니다. 파일을 여기로 끌어다 놓으세요.</p>';
  return `<div class="files ${S.view}" role="listbox" aria-multiselectable="true" aria-label="${esc(here.name)} 폴더">${nodes.map((n) => {
    const item = sending.find((i) => i.name === n.name);
    const sel = S.sel[pane].includes(n.name);
    const name = S.rename?.pane === pane && S.rename.name === n.name ? `<input class="rename" aria-label="새 이름" value="${esc(n.name)}">` : `<span class="name">${esc(n.name)}</span>`;
    const size = item ? `<span class="ring" data-bar="${esc(n.name)}" style="--p:${(item.done / item.size) * 100}" role="img" aria-label="보내는 중"></span>` : n.children ? `${n.children.length}개` : mb(n.mb);
    return `<div class="file ${item ? 'sending' : ''}" role="option" tabindex="0" aria-selected="${sel}" draggable="${!item}" data-pane="${pane}" data-name="${esc(n.name)}">${icon(iconOf(n), `f-${iconOf(n)}`)}${name}<span class="size">${size}</span><span class="date">${n.date}</span></div>`;
  }).join('')}</div>`;
}
function pane(id) {
  const offline = id === 'phone' && !S.connected;
  const count = folder(id).children.length;
  const crumbs = [id === 'mac' ? '예시 맥' : DEVICE, ...S.path[id]];
  return `<div class="pane ${offline ? 'offline' : ''}" data-drop="${id}">
    ${offline ? `<p class="offline-line">${icon('cable')}${S.ejected ? '꺼낸 휴대폰입니다.' : '연결이 끊겨 마지막으로 본 목록입니다.'}</p>` : ''}
    ${rows(id)}
    <footer class="path"><span>${crumbs.map(esc).join(' › ')}</span><span>${count}개 항목</span></footer></div>`;
}
const paneTools = (id) => iconBtn('up', 'back', '상위 폴더', { arg: id, disabled: !S.path[id].length })
  + iconBtn('view', 'grid', '아이콘으로 보기', { arg: 'grid', on: S.view === 'grid' }) + iconBtn('view', 'list', '목록으로 보기', { arg: 'list', on: S.view === 'list' })
  + iconBtn('newFolder', 'plus', '새 폴더', { arg: id }) + iconBtn('menu', 'more', '선택한 항목 동작', { arg: id, disabled: !S.sel[id].length });
const place = (id, path, label, name) => `<button type="button" class="place" data-act="go" data-arg="${[id, ...path].join('/')}" ${S.active === id && S.path[id].join() === path.join() ? 'aria-current="true"' : ''}>${icon(name)}<span>${label}</span></button>`;
function sidebar(withMac = false) {
  const shown = S.connected || S.scene > 0;
  return `<nav class="side" aria-label="사이드바">${withMac ? `<p>즐겨찾기</p>${place('mac', ['수업 준비'], '수업 준비', 'folder')}${place('mac', ['다운로드'], '다운로드', 'folder')}` : '<p>즐겨찾기</p><span class="place still">' + icon('folder') + '<span>수업 준비</span></span><span class="place still">' + icon('folder') + '<span>다운로드</span></span>'}
    <p>위치</p>${withMac ? place('mac', [], '예시 맥', 'mac') : `<span class="place still">${icon('mac')}<span>예시 맥</span></span>`}
    ${shown ? `<div class="place-row ${S.connected ? '' : 'dim'}">${place('phone', [], DEVICE, 'phone')}${S.connected ? iconBtn('eject', 'eject', `${DEVICE} 꺼내기`) : ''}</div>` : ''}</nav>`;
}
function finder(id, { side = true } = {}) {
  const title = S.path[id].at(-1) || (id === 'mac' ? '예시 맥' : DEVICE);
  return win(`finder ${side ? '' : 'no-side'}`, esc(title), paneTools(id), `<div class="finder-body">${side ? sidebar() : ''}${pane(id)}</div>`);
}
/* 가안과 나안이 함께 쓰는 Finder 배치. 우리 앱의 자리만 두 안이 다르다. */
function finderDesk() {
  if (S.scene === 0) return S.connected ? finder('phone') + phone() : win('finder', '예시 맥', '', `<div class="finder-body">${sidebar()}<div class="pane"><p class="empty">연결을 마치면 왼쪽 「위치」에 ${DEVICE}이 나타납니다.</p></div></div>`) + phone();
  if (S.scene === 1) return finder('phone');
  if (S.scene === 4) return aiWindow() + finder('phone', { side: false });
  return finder('mac', { side: false }) + finder('phone');
}

/* ---------- AI 대화 ---------- */
function aiWindow() {
  const line = (state, text) => `<li class="${state}">${text}</li>`;
  const lines = [];
  if (S.ai !== 'idle') lines.push(line(S.ai === 'put' ? 'now' : '', `<code>put</code> 2개를 「수업자료」에 ${S.ai === 'put' ? '넣는 중' : S.ai === 'stopped' ? '넣기 취소됨' : '넣음'}`));
  if (['ask', 'done', 'refused'].includes(S.ai)) lines.push(line(S.ai === 'ask' ? 'now' : '', `<code>delete</code> 「녹음」의 3개, ${{ ask: '사용자 확인을 기다리는 중', done: '확인 후 삭제함', refused: '사용자가 취소함' }[S.ai]}`));
  const reply = { done: '파일 2개를 넣고, 확인해 주신 녹음 3개를 삭제했습니다.', refused: '파일 2개를 넣었습니다. 녹음은 취소하셔서 그대로 두었습니다.', stopped: '전송이 취소되어 멈췄습니다. 녹음은 삭제하지 않았습니다.' }[S.ai];
  return win('ai-win', 'AI 대화(예시)', '', `<div class="chat"><p class="me">2강 강의안이랑 음원을 휴대폰 수업자료 폴더에 넣고, 1월부터 3월까지 녹음은 지워 줘.</p>
    ${lines.length ? `<ul class="calls">${lines.join('')}</ul>` : ''}${reply ? `<p class="bot">${reply}</p>` : ''}
    ${S.ai === 'idle' ? `<div class="actions">${btn('runAi', '보내기', { cls: 'primary' })}</div>` : ''}</div>`);
}

/* ---------- 확인 창 ---------- */
function sheet() {
  if (!S.sheet) return '';
  const { type } = S.sheet;
  const done = btn('closeSheet', '닫기');
  const [title, body, actions] = {
    conflict: () => ['같은 이름의 파일이 있습니다', `<p>「${esc(S.sheet.same.join('」, 「'))}」이 이미 있습니다. 대치하면 휴대폰에 있던 파일은 되돌릴 수 없습니다.</p>`, btn('closeSheet', '취소') + btn('conflict', '건너뛰기', { arg: 'skip' }) + btn('conflict', '대치', { arg: 'replace', cls: 'danger' }) + btn('conflict', '둘 다 유지', { arg: 'both', cls: 'primary' })],
    delete: () => [`${S.sheet.names.length}개를 삭제할까요?`, `<p>「${esc(S.sheet.names.join('」, 「'))}」${S.sheet.pane === 'phone' ? '을 바로 삭제합니다. 휴대폰에는 휴지통이 없어 되돌릴 수 없습니다.' : '을 맥의 휴지통으로 옮깁니다.'}</p>`, btn('closeSheet', '취소') + btn('removeNow', '삭제', { cls: 'danger' })],
    look: () => [esc(S.sheet.node.name), `<div class="look">${icon(iconOf(S.sheet.node), 'big')}</div><p>${kindOf(S.sheet.node)}, ${mb(sizeOf(S.sheet.node))}, ${S.sheet.node.date}</p>`, done],
    busy: () => ['아직 전송 중입니다', '<p>전송이 끝나거나 취소한 뒤에 꺼낼 수 있습니다.</p>', done],
    settings: () => ['설정', settings(), done],
  }[type]();
  return `<div class="veil"><div class="sheet" role="dialog" aria-modal="true" aria-labelledby="sheet-title" tabindex="-1"><h2 id="sheet-title">${title}</h2>${body}<div class="actions">${actions}</div></div></div>`;
}
function contextMenu() {
  if (!S.menu) return '';
  const { x, y, pane: id } = S.menu;
  const item = (act, label, key) => `<button type="button" role="menuitem" data-act="${act}" data-arg="${id}">${label}<kbd>${key}</kbd></button>`;
  return `<div class="menu" role="menu" style="left:${x}px;top:${y}px">${item('open', '열기', '')}${item('look', '훑어보기', '스페이스')}${item('rename', '이름 바꾸기', 'Enter')}${item('copy', '복사', '⌘C')}${item('remove', '삭제', '⌘⌫')}</div>`;
}

/* ---------- 시안 틀 ---------- */
function mockBar() {
  const cableBtn = S.scene === 3 ? (S.connected ? btn('pull', `${icon('cable')}케이블 뽑기`) : btn('replug', `${icon('cable')}케이블 다시 꽂기`)) : '';
  const sendBtn = S.scene === 2 && !S.job ? btn('send', '끌지 않고 넣기') : '';
  return `<header class="mock"><a href="index.html?theme=${theme}">시안 목록</a><h1>${VARIANT.name}</h1>
    <div class="seg" role="group" aria-label="장면">${SCENES.map((s, n) => `<button type="button" data-act="scene" data-arg="${n}" aria-pressed="${n === S.scene}">${n + 1}. ${s}</button>`).join('')}</div>
    ${themeSwitch()}
    <p class="hint">${HINTS[S.scene]}</p><span class="mock-tools">${sendBtn}${cableBtn}${btn('scene', '장면 처음부터', { arg: S.scene })}</span></header>`;
}
const themeSwitch = () => `<div class="seg small" role="group" aria-label="미리 볼 화면 모드">${[['system', '시스템'], ['light', '밝게'], ['dark', '어둡게']].map(([v, l]) => `<button type="button" data-act="theme" data-arg="${v}" aria-pressed="${theme === v}">${l}</button>`).join('')}</div>`;
const applyTheme = () => { document.documentElement.dataset.theme = theme; };

function render() {
  const el = document.activeElement;
  const key = el?.dataset?.act ? `[data-act="${el.dataset.act}"][data-arg="${CSS.escape(el.dataset.arg || '')}"]` : el?.dataset?.name ? `[data-pane="${el.dataset.pane}"][data-name="${CSS.escape(el.dataset.name)}"]` : null;
  document.getElementById('app').innerHTML = `${mockBar()}<main class="desk ${VARIANT.id} scene-${S.scene + 1}">
    <div class="menubar"><strong>${VARIANT.menubar || 'Finder'}</strong><span>파일</span><span>편집</span><span>보기</span><span class="gap"></span>${VARIANT.extra?.() || ''}<span>오후 2:30</span></div>
    <div class="desk-body">${VARIANT.body()}</div>${S.message ? `<p class="toast" role="status">${S.message}</p>` : ''}${sheet()}</main>${contextMenu()}`;
  const input = document.querySelector('.rename');
  if (input) { input.focus(); input.setSelectionRange(0, input.value.lastIndexOf('.') > 0 ? input.value.lastIndexOf('.') : input.value.length); }
  else if (S.sheet) document.querySelector('.sheet').focus();
  else if (key) document.querySelector(key)?.focus({ preventScroll: true });
}
function act(name, arg) { S.message = ''; if (name !== 'menu') S.menu = null; ACT[name](arg); render(); }
function commitRename(save) {
  const { pane: id, name } = S.rename;
  const value = document.querySelector('.rename').value.trim();
  const here = folder(id);
  S.rename = null;
  if (save && value && value !== name) {
    if (here.children.some((c) => c.name === value)) S.message = `「${esc(value)}」 이름이 이미 있습니다.`;
    else { here.children.find((c) => c.name === name).name = value; S.sel[id] = [value]; }
  }
  render();
}

function bind() {
  document.addEventListener('click', (e) => {
    if (e.target.closest('.rename')) return;
    if (S.rename) commitRename(true);
    const control = e.target.closest('[data-act]');
    if (control?.dataset.act === 'menu') {
      const r = control.getBoundingClientRect();
      S.menu = { pane: control.dataset.arg, x: Math.max(8, r.right - 200), y: r.bottom + 4 };
      return render();
    }
    if (control) return act(control.dataset.act, control.dataset.arg);
    const row = e.target.closest('.file');
    if (row) {
      const { pane: id, name } = row.dataset;
      S.active = id; S.menu = null;
      if (e.metaKey) S.sel[id] = S.sel[id].includes(name) ? S.sel[id].filter((n) => n !== name) : [...S.sel[id], name];
      else S.sel[id] = [name];
      if (e.detail === 2) ACT.open(id);
      row.focus();
      return render();
    }
    if (S.menu) { S.menu = null; render(); }
  });
  document.addEventListener('contextmenu', (e) => {
    const row = e.target.closest('.file');
    if (!row) return;
    e.preventDefault();
    const { pane: id, name } = row.dataset;
    if (!S.sel[id].includes(name)) S.sel[id] = [name];
    S.active = id;
    S.menu = { pane: id, x: Math.min(e.clientX, innerWidth - 210), y: Math.min(e.clientY, innerHeight - 190) };
    render();
  });
  document.addEventListener('keydown', (e) => {
    if (S.rename) { if (e.key === 'Enter' && !e.isComposing) commitRename(true); if (e.key === 'Escape') commitRename(false); return; }
    if (e.key === 'Escape' && (S.sheet || S.menu)) { S.sheet = null; S.menu = null; return render(); }
    if (S.sheet) {
      if (e.key === 'Tab') trapFocus(e);
      return;
    }
    if (e.target.closest('button, a, input')) return;
    const id = e.target.closest('.file')?.dataset.pane || S.active;
    const list = folder(id).children.map((c) => c.name);
    const cmd = e.metaKey || e.ctrlKey;
    const run = (name) => { e.preventDefault(); act(name, id); };
    if (cmd && e.key === 'a') { e.preventDefault(); S.sel[id] = list; render(); }
    else if (cmd && e.key === 'c' && S.sel[id].length) run('copy');
    else if (cmd && e.key === 'v') run('paste');
    else if (cmd && e.key === 'Backspace') run('remove');
    else if (e.key === 'Enter') { if (!S.sel[id].length && e.target.dataset.name) S.sel[id] = [e.target.dataset.name]; run('rename'); }
    else if (e.key === ' ') { if (e.target.dataset.name) S.sel[id] = [e.target.dataset.name]; run('look'); }
    else if (['ArrowDown', 'ArrowUp', 'ArrowRight', 'ArrowLeft'].includes(e.key)) {
      const all = [...document.querySelectorAll(`.file[data-pane="${id}"]`)];
      const at = all.findIndex((r) => r.dataset.name === (e.target.dataset.name || S.sel[id][0]));
      const next = all[Math.min(all.length - 1, Math.max(0, at + (/Down|Right/.test(e.key) ? 1 : -1)))];
      if (next) { e.preventDefault(); S.sel[id] = [next.dataset.name]; next.focus(); render(); }
    }
  });
  document.addEventListener('dragstart', (e) => {
    const row = e.target.closest?.('.file');
    if (!row) return;
    const { pane: id, name } = row.dataset;
    const names = S.sel[id].includes(name) ? S.sel[id] : [name];
    e.dataTransfer.setData('text/plain', JSON.stringify({ id, names }));
    e.dataTransfer.effectAllowed = 'copy';
  });
  document.addEventListener('dragover', (e) => {
    const zone = e.target.closest?.('[data-drop]');
    document.querySelectorAll('.over').forEach((z) => z !== zone && z.classList.remove('over'));
    if (zone) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; zone.classList.add('over'); }
  });
  document.addEventListener('drop', (e) => {
    const zone = e.target.closest?.('[data-drop]');
    if (!zone) return;
    e.preventDefault(); zone.classList.remove('over');
    let data;
    try { data = JSON.parse(e.dataTransfer.getData('text/plain')); } catch { return; } // 바깥에서 끌어온 것은 받지 않는다
    if (data?.names && data.id !== zone.dataset.drop) requestCopy(zone.dataset.drop, folder(data.id).children.filter((c) => data.names.includes(c.name)));
  });
}
function trapFocus(e) {
  const stops = [...document.querySelectorAll('.sheet button, .sheet input')];
  const edge = e.shiftKey ? stops[0] : stops.at(-1);
  if (document.activeElement === edge || !stops.includes(document.activeElement)) { e.preventDefault(); (e.shiftKey ? stops.at(-1) : stops[0]).focus(); }
}
function start(variant) {
  VARIANT = variant;
  applyTheme(); bind();
  reset(Math.min(4, Math.max(0, (parseInt(params.get('scene'), 10) || 1) - 1)));
}
