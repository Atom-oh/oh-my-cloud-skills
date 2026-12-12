/**
 * Remarp public API (window.Remarp). First chunk of remarp.js, so slide scripts and
 * later chunks can reach it. remarp-start.js sets Remarp.deck once the instance exists.
 */
(function () {
  'use strict';

  // Slide-script registrations made before SlideFramework.init(); bound to slides in init.
  const pending = [];
  const listeners = { change: [], step: [] };

  function slideAt(index) {
    const fw = api.deck;
    return fw && fw.slides ? fw.slides[index] || null : null;
  }

  function describe(index) {
    const slide = slideAt(index);
    if (!slide) return { index: index, id: null, block: null };
    const block = slide.closest('.rp-block');
    return {
      index: index,
      id: slide.dataset.rpId || null,
      block: (block && block.dataset.rpBlock) || slide.dataset.block || null
    };
  }

  function emit(event, index) {
    const payload = describe(index);
    listeners[event].slice().forEach(fn => {
      try { fn(payload); } catch (e) { console.error(e); }
    });
  }

  const api = {
    version: '__RP_FW_VERSION__',
    deck: null,

    // target: the slide-script's <script> (document.currentScript) or the slide element.
    // handlers: { enter(slide), leave(slide), steps: { down(slide), up(slide), state(slide) } }.
    onSlide(target, handlers) {
      const fw = api.deck;
      if (fw && fw.initialized) fw.bindSlideScript(target, handlers || {});
      else pending.push({ target: target, handlers: handlers || {} });
    },

    // Internal: registrations not yet bound; SlideFramework.init takes them all.
    _takePending() {
      return pending.splice(0, pending.length);
    },

    // A 0-based index or a data-rp-id.
    go(indexOrId) {
      const fw = api.deck;
      if (!fw || !fw.slides) return;
      const index = typeof indexOrId === 'number'
        ? indexOrId
        : fw.slides.findIndex(s => s.dataset.rpId === String(indexOrId));
      if (index >= 0 && index < fw.slides.length) fw.goTo(index);
    },

    current() {
      return describe(api.deck ? api.deck.currentSlide : 0);
    },

    on(event, fn) {
      if (!listeners[event]) throw new Error('Remarp.on: unknown event ' + event);
      if (typeof fn === 'function') listeners[event].push(fn);
    }
  };

  document.addEventListener('rp:slidechange', e => emit('change', e.detail.index));
  document.addEventListener('rp:stepchange', e => emit('step', e.detail.index));

  window.Remarp = api;
})();
