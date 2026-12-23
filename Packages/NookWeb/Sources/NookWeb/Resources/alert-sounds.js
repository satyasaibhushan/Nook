// Nook Alert Sounds
// The short clips a page plays for new mail or a message. Two WebKit behaviours
// turn them into noise long after the event.
//
// 1. WebKit loads no media for a page outside a window. A clip played in a background tab waits
//    and sounds when the person opens the tab. One that waited is dropped here.
// 2. A finished clip stays the last thing played, so the Play key plays it again. It is muted
//    once it ends, which takes it out of Now Playing, and gets its sound back when the page next
//    plays it. The page always reads the muted value it set.
//
// Longer audio is content and is left alone.
(() => {
  const proto = HTMLMediaElement.prototype;
  const muted = Object.getOwnPropertyDescriptor(proto, 'muted');
  const nativePlay = proto.play;
  if (!muted || !muted.get || !muted.set || !nativePlay) return;

  const LONGEST_ALERT = 5; // seconds
  const STALE_AFTER = 2000; // milliseconds
  const heldSince = new WeakMap(); // clip -> when a hidden page asked to play it
  const parked = new WeakMap(); // finished clip -> the muted value its page set
  const watched = new WeakSet();

  const isAlert = clip => !clip.loop && clip.duration <= LONGEST_ALERT;

  function unpark(clip) {
    if (!parked.has(clip)) return;
    const value = parked.get(clip);
    parked.delete(clip);
    muted.set.call(clip, value);
  }

  function watch(clip) {
    if (watched.has(clip)) return;
    watched.add(clip);
    clip.addEventListener('loadedmetadata', () => {
      const since = heldSince.get(clip);
      heldSince.delete(clip);
      if (since !== undefined && Date.now() - since > STALE_AFTER && isAlert(clip)) clip.pause();
    });
    clip.addEventListener('ended', () => {
      if (!isAlert(clip) || parked.has(clip)) return;
      parked.set(clip, muted.get.call(clip));
      muted.set.call(clip, true);
    });
    // A new source can start through autoplay, without another play().
    clip.addEventListener('loadstart', () => unpark(clip));
  }

  Object.defineProperty(proto, 'muted', {
    ...muted,
    get() { return parked.has(this) ? parked.get(this) : muted.get.call(this); },
    set(value) {
      if (parked.has(this)) parked.set(this, Boolean(value));
      else muted.set.call(this, value);
    },
  });

  proto.play = {
    play() {
      if (this instanceof HTMLAudioElement) {
        watch(this);
        unpark(this);
        if (!document.hidden || this.readyState > 0) heldSince.delete(this);
        else if (!heldSince.has(this)) heldSince.set(this, Date.now());
      }
      return nativePlay.apply(this, arguments);
    },
  }.play;
})();
