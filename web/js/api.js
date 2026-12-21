// 공통: Supabase 연결, RPC 호출, 화면 도우미
const CFG = window.APP_CONFIG;
const sb = window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
});

// RPC 한 번 호출. 서버가 {success, code, message, data} 를 돌려줍니다.
async function rpc(name, args) {
  const { data, error } = await sb.rpc(name, args || {});
  if (error) {
    if (error.code === '42501') return { success: false, code: 'FORBIDDEN', message: '권한이 없습니다.' };
    console.error(name, error);
    return { success: false, code: 'NETWORK', message: '서버와 통신하지 못했습니다. 잠시 후 다시 시도해 주세요.' };
  }
  return data;
}
// 목록형 RPC(public_sessions 등)는 배열/객체를 그대로 돌려줍니다.
async function rpcRaw(name, args) {
  const { data, error } = await sb.rpc(name, args || {});
  if (error) { console.error(name, error); throw error; }
  return data;
}

const esc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const $ = (sel, root) => (root || document).querySelector(sel);
const $$ = (sel, root) => [...(root || document).querySelectorAll(sel)];
const WD = ['일','월','화','수','목','금','토'];
function kst(iso) {            // 2026-12-01(화) 10:00
  if (!iso) return '';
  const d = new Date(iso), z = new Date(d.getTime() + 9 * 3600000);
  const p = n => String(n).padStart(2, '0');
  return `${z.getUTCFullYear()}-${p(z.getUTCMonth() + 1)}-${p(z.getUTCDate())}(${WD[z.getUTCDay()]}) ${p(z.getUTCHours())}:${p(z.getUTCMinutes())}`;
}
function fmtPhone(v) {
  const d = String(v || '').replace(/\D/g, '').slice(0, 11);
  if (d.length < 8) return d.length > 3 ? d.slice(0, 3) + '-' + d.slice(3) : d;
  return d.length <= 10 ? d.replace(/(\d{3})(\d{3,4})(\d{0,4})/, (_, a, b, c) => c ? `${a}-${b}-${c}` : `${a}-${b}`)
                        : d.replace(/(\d{3})(\d{4})(\d{4})/, '$1-$2-$3');
}
function bindPhone(el) { el.addEventListener('input', () => { el.value = fmtPhone(el.value); }); }
function show(el, kind, text) { el.className = 'msg ' + kind; el.textContent = text; el.classList.remove('hide'); }
function contactLine() { return `☎️ ${esc(CFG.CONTACT_PHONE)} · 📧 ${esc(CFG.CONTACT_EMAIL)}`; }
