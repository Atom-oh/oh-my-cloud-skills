/**
 * Last chunk of remarp.js: construct the one framework instance while <head> runs,
 * so inline slide scripts see window.deck, then run init() once the DOM is parsed.
 */
(function () {
  'use strict';
  const instance = new SlideFramework();
  window.deck = instance;
  window.Remarp.deck = instance;
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', () => instance.init());
  } else {
    instance.init();
  }
})();
