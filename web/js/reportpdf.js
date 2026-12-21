// 연구개발과제 현장컨설팅 결과서 PDF 만들기 (브라우저에서 바로 생성, 서버·외부 사이트 불필요)
// 양식(한글 파일)과 같은 모양의 표를 캔버스에 그린 뒤 A4 PDF 로 묶습니다. 내용이 길면 자동으로 다음 쪽으로 이어집니다.
// 필요: js/vendor/pdf-lib.min.js (PDFLib)
(function () {
  const W = 1240, H = 1754;                 // A4, 150dpi
  const X0 = 120, TW = 1000;                // 표 왼쪽 시작, 표 너비
  const C1 = 111, C2 = 277, CV = TW - C1 - C2;
  const TOP1 = 250, TOP2 = 110, BOTTOM = H - 110;
  const FONT = '"Malgun Gothic","맑은 고딕","Apple SD Gothic Neo","Noto Sans KR","Noto Sans CJK KR",sans-serif';
  const F = { body: `23px ${FONT}`, bold: `bold 23px ${FONT}`, title: `bold 42px ${FONT}`, small: `18px ${FONT}` };
  const LH = 37, PAD = 16, GRAY = '#e6e6e6';

  let logoImg = null;
  function loadLogo() {
    if (logoImg) return Promise.resolve(logoImg);
    return new Promise(res => { const i = new Image(); i.onload = () => res(logoImg = i); i.onerror = () => res(null);
      i.src = new URL('img/logo.png', document.baseURI).href; });
  }

  // 글줄 나누기: 줄바꿈(\n) 존중, 공백 위치 우선, 긴 단어는 글자 단위
  function wrap(ctx, text, maxW) {
    const out = [];
    for (const para of String(text == null ? '' : text).replace(/\r/g, '').split('\n')) {
      if (para === '') { out.push(''); continue; }
      let line = '', lastSp = -1;
      for (const ch of para) {
        const t = line + ch;
        if (ctx.measureText(t).width > maxW && line !== '') {
          if (lastSp > 0 && ch !== ' ') { out.push(line.slice(0, lastSp).replace(/\s+$/, '')); line = line.slice(lastSp).replace(/^\s+/, '') + ch; }
          else { out.push(line.replace(/\s+$/, '')); line = ch === ' ' ? '' : ch; }
          lastSp = -1;
        } else { line = t; }
        if (ch === ' ') lastSp = line.length;
      }
      out.push(line);
    }
    return out;
  }

  // 표 행 정의 → 쪽 배치
  function layout(ctx, rep) {
    const rows = [];   // {kind:'cells', h, cells:[{x,w,text,fill,align,bold,vspan?}]} | {kind:'text', label, lines, min}
    const fixed = (h, cells) => rows.push({ kind: 'fixed', h, cells });
    const R = 48;
    const info = [['전문기관', rep.agency], ['과제번호', rep.projectNo], ['과제명', rep.projectName], ['연구개발기관', rep.org],
                  ['담당자(이름, 이메일)', [rep.name, rep.email].filter(Boolean).join(' / ')]];
    ctx.font = F.body;
    // 과제정보: 값이 길면 행 높이를 늘림
    info.forEach(([k, v], i) => {
      const lines = wrap(ctx, v, CV - PAD * 2), h = Math.max(R, lines.length * LH + 14);
      fixed(h, [{ x: C1, w: C2, text: k, align: 'c' }, { x: C1 + C2, w: CV, lines, align: 'l' }], { group: i === 0 });
      rows[rows.length - 1].group = i;     // 0..4 → 왼쪽 '과제정보' 병합 칸
    });
    const dw = 100, dv = 203, nw = 107, nv = TW - C1 - C2 - dw - dv - nw;
    rows.push({ kind: 'fixed', h: 84, perf: true, cells: [
      { x: 0, w: C1, text: '컨설팅\n수행', align: 'c', bold: true },
      { x: C1, w: C2, text: '태성회계법인', align: 'c' },
      { x: C1 + C2, w: dw, text: '날짜', align: 'c' },
      { x: C1 + C2 + dw, w: dv, text: rep.consultDate || '', align: 'c' },
      { x: C1 + C2 + dw + dv, w: nw, text: '이름', align: 'c' },
      { x: C1 + C2 + dw + dv + nw, w: nv, text: rep.consultantName || '', align: 'c' }] });
    const items = (rep.items && rep.items.length ? rep.items : [{ q: '', a: '' }]);
    items.forEach((it, i) => {
      const n = items.length > 1 || true ? `${i + 1}. ` : '';
      rows.push({ kind: 'text', label: '문의\n내용', text: n + (it.q || ''), min: i === 0 ? 150 : 100 });
      rows.push({ kind: 'text', label: '컨설팅\n내용', text: n + (it.a || ''), min: i === 0 ? 260 : 130 });
    });

    // 쪽에 배치
    const pages = []; let page = { items: [], y: TOP1 }; pages.push(page);
    const newPage = () => { page = { items: [], y: TOP2 }; pages.push(page); };
    const firstInfo = () => rows.findIndex(r => r.group === 0);
    // 과제정보+수행 행은 한 덩어리로 첫 쪽에 둠 (높이는 항상 한 쪽보다 작음)
    for (const r of rows) {
      if (r.kind === 'fixed') {
        if (page.y + r.h > BOTTOM) newPage();
        page.items.push({ r, y: page.y, h: r.h }); page.y += r.h;
      } else {
        ctx.font = F.body;
        const lines = wrap(ctx, r.text, TW - C1 - PAD * 2);
        let from = 0, first = true;
        while (from < lines.length || first) {
          const room = BOTTOM - page.y;
          const minH = first ? Math.min(r.min, room) : 0;
          let fit = Math.max(1, Math.floor((room - PAD * 2 + 6) / LH));
          const rest = lines.length - from;
          if (room < LH + PAD * 2 && rest > 0) { newPage(); continue; }
          const take = Math.min(rest, fit);
          const h = Math.max(take * LH + PAD * 2 - 6, first && take === rest ? r.min : 0, first ? Math.min(r.min, room) : 0);
          page.items.push({ r, y: page.y, h: Math.min(h, BOTTOM - page.y), lines: lines.slice(from, from + take), cont: !first });
          page.y += Math.min(h, BOTTOM - page.y); from += take; first = false;
          if (from < lines.length) newPage();
        }
      }
    }
    return pages;
  }

  function drawPage(ctx, pg, idx, total, rep, logo) {
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, W, H);
    ctx.strokeStyle = '#000'; ctx.lineWidth = 2; ctx.fillStyle = '#000'; ctx.textBaseline = 'middle';
    if (idx === 0) {
      if (logo) { const lw = 190, lh = lw * logo.height / logo.width; ctx.drawImage(logo, X0, 85, lw, lh); }
      ctx.font = F.title; ctx.textAlign = 'center'; ctx.fillText('연구개발과제 현장컨설팅 결과서', W / 2, 205);
    }
    const cell = (x, y, w, h, fill) => { if (fill) { ctx.fillStyle = fill; ctx.fillRect(X0 + x, y, w, h); ctx.fillStyle = '#000'; } ctx.strokeRect(X0 + x, y, w, h); };
    const txt = (x, y, w, h, text, align, bold) => {
      ctx.font = bold ? F.bold : F.body; ctx.fillStyle = '#000';
      const ls = String(text).split('\n'), top = y + h / 2 - (ls.length - 1) * LH / 2;
      ctx.textAlign = align === 'c' ? 'center' : 'left';
      ls.forEach((l, i) => ctx.fillText(l, align === 'c' ? X0 + x + w / 2 : X0 + x + PAD, top + i * LH));
    };
    // '과제정보' 병합 칸
    const infoRows = pg.items.filter(it => it.r.group !== undefined);
    if (infoRows.length) {
      const y1 = infoRows[0].y, y2 = infoRows[infoRows.length - 1].y + infoRows[infoRows.length - 1].h;
      cell(0, y1, C1, y2 - y1, null); txt(0, y1, C1, y2 - y1, '과제\n정보', 'c', true);
    }
    for (const it of pg.items) {
      const r = it.r;
      if (r.kind === 'fixed') {
        for (const c of r.cells) {
          if (c.x === 0 && c.w === C1 && r.perf) { cell(0, it.y, C1, it.h); txt(0, it.y, C1, it.h, c.text, 'c', true); continue; }
          cell(c.x, it.y, c.w, it.h);
          if (c.lines) { ctx.font = F.body; ctx.textAlign = 'left'; const top = it.y + it.h / 2 - (c.lines.length - 1) * LH / 2;
            c.lines.forEach((l, i) => ctx.fillText(l, X0 + c.x + PAD, top + i * LH)); }
          else txt(c.x, it.y, c.w, it.h, c.text, c.align);
        }
      } else {
        cell(0, it.y, C1, it.h, GRAY); txt(0, it.y, C1, it.h, it.cont ? '(계속)' : r.label, 'c', true);
        cell(C1, it.y, TW - C1, it.h);
        ctx.font = F.body; ctx.textAlign = 'left'; ctx.fillStyle = '#000';
        it.lines.forEach((l, i) => ctx.fillText(l, X0 + C1 + PAD, it.y + PAD + LH / 2 - 3 + i * LH));
      }
    }
    if (total > 1) { ctx.font = F.small; ctx.fillStyle = '#666'; ctx.textAlign = 'center'; ctx.fillText(`${idx + 1} / ${total}`, W / 2, H - 55); }
  }

  async function buildReportPdf(rep) {
    if (!window.PDFLib) throw new Error('PDF 도구를 불러오지 못했습니다.');
    try { await document.fonts.load(F.body, '가'); await document.fonts.load(F.bold, '가'); } catch (e) {}
    const logo = await loadLogo();
    const cv = document.createElement('canvas'); cv.width = W; cv.height = H; const ctx = cv.getContext('2d');
    const pages = layout(ctx, rep);
    const pdf = await PDFLib.PDFDocument.create();
    pdf.setTitle('연구개발과제 현장컨설팅 결과서'); pdf.setAuthor('태성회계법인'); pdf.setProducer('설명회 관리 시스템');
    for (let i = 0; i < pages.length; i++) {
      drawPage(ctx, pages[i], i, pages.length, rep, logo);
      const blob = await new Promise(res => cv.toBlob(res, 'image/jpeg', 0.93));
      const img = await pdf.embedJpg(new Uint8Array(await blob.arrayBuffer()));
      pdf.addPage([595.28, 841.89]).drawImage(img, { x: 0, y: 0, width: 595.28, height: 841.89 });
    }
    return pdf.save();
  }

  function reportFileName(rep) {
    const s = x => String(x || '').replace(/[\\/:*?"<>|\s]+/g, '_').slice(0, 30);
    return `현장컨설팅결과서_${s(rep.org)}_${s(rep.name)}_${s(rep.consultDate)}.pdf`;
  }
  async function downloadReportPdf(rep) {
    const bytes = await buildReportPdf(rep);
    const url = URL.createObjectURL(new Blob([bytes], { type: 'application/pdf' }));
    const a = document.createElement('a'); a.href = url; a.download = reportFileName(rep); document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  }
  window.buildReportPdf = buildReportPdf; window.downloadReportPdf = downloadReportPdf; window.reportFileName = reportFileName;
})();
