(function () {
  var pages = Array.prototype.slice.call(document.querySelectorAll('.page'));
  var at = 0;
  window.clicks = 0;
  function go(n) {
    at = Math.max(0, Math.min(pages.length - 1, n));
    pages.forEach(function (p, k) { p.classList.toggle('on', k === at); });
  }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'ArrowRight') go(at + 1);
    if (e.key === 'ArrowLeft') go(at - 1);
    if (e.key === 'Home') go(0);
  });
  document.getElementById('next').addEventListener('click', function () { window.clicks++; go(at + 1); });
})();
