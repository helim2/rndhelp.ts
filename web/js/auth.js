try { if (new URLSearchParams(location.search).get('embed')) document.documentElement.classList.add('embed'); } catch (e) {}
// 직원/관리자 로그인: 관리자가 만들어 준 이메일+비밀번호로 로그인합니다. (메일 발송 불필요)
async function requireLogin(onReady) {
  const gate = $('#gate'), app = $('#app');
  const { data } = await sb.auth.getSession();
  if (!data.session) {
    app.classList.add('hide'); gate.classList.remove('hide');
    const go = async () => {
      const email = $('#loginEmail').value.trim(), pw = $('#loginPw').value, m = $('#loginMsg');
      if (!email || !pw) return show(m, 'err', '이메일과 비밀번호를 입력해 주세요.');
      const { error } = await sb.auth.signInWithPassword({ email, password: pw });
      if (error) show(m, 'err', '로그인하지 못했습니다. 이메일과 비밀번호를 확인해 주세요.'); else location.reload();
    };
    $('#btnLogin').onclick = go;
    $('#loginPw').addEventListener('keydown', e => { if (e.key === 'Enter') go(); });
    sb.auth.onAuthStateChange((ev, s) => { if (s) location.reload(); });
    return;
  }
  gate.classList.add('hide'); app.classList.remove('hide');
  $('#who').textContent = data.session.user.email;
  $('#btnLogout').onclick = async () => { await sb.auth.signOut(); location.reload(); };
  onReady(data.session);
}
const GATE_HTML = `<div id="gate" class="card hide" style="max-width:420px;margin:30px auto">
  <h2>로그인</h2><label for="loginEmail">이메일</label><input id="loginEmail" type="email" autocomplete="username">
  <label for="loginPw" style="margin-top:10px">비밀번호</label><input id="loginPw" type="password" autocomplete="current-password">
  <div style="margin-top:10px"><button id="btnLogin">로그인</button></div><div id="loginMsg" class="msg hide"></div></div>`;
