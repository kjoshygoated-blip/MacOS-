// Shared by every app window: theme, window dragging, focus and shortcut forwarding
(function () {
  let P = null;
  try { if (window.parent !== window && window.parent.OS) P = window.parent.OS; } catch (e) {}
  window.OSP = P;
  window.OST = new URLSearchParams(location.search).get('t');
  window.OSApplyTheme = function () {
    document.documentElement.dataset.theme = P ? P.theme() : (matchMedia('(prefers-color-scheme:dark)').matches ? 'dark' : 'light');
    if (P) { document.documentElement.style.setProperty('--accent', P.settings.accent); document.documentElement.style.setProperty('--acc', P.settings.accent); }
  };
  OSApplyTheme();
  if (!P) return;
  document.addEventListener('mousedown', function (e) {
    P.focusFrame(window);
    if (e.button !== 0) return;
    const d = e.target.closest('[data-drag]');
    if (!d || e.target.closest('button,input,textarea,select,a,[contenteditable],.nodrag')) return;
    const move = ev => P.dragMove(window, ev.screenX, ev.screenY);
    const up = () => { removeEventListener('mousemove', move, true); removeEventListener('mouseup', up, true); P.dragEnd(window); };
    P.dragStart(window, e.screenX, e.screenY);
    addEventListener('mousemove', move, true);
    addEventListener('mouseup', up, true);
  }, true);
  document.addEventListener('dblclick', function (e) {
    if (e.target.closest('[data-drag]') && !e.target.closest('button,input,textarea,select,.nodrag')) P.zoom(window);
  });
  document.addEventListener('keydown', function (e) { P.key(e); });
  ['mousemove', 'keydown', 'mousedown'].forEach(function (ev) { document.addEventListener(ev, function () { P.touch && P.touch(); }, true); });
})();
