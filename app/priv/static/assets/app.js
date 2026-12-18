// App glue — loaded AFTER the vendored phoenix.min.js and
// phoenix_live_view.js script tags (classic scripts; the LV bundle
// exposes a top-level `var LiveView`, phoenix exposes `var Phoenix`).
(function () {
  var csrf = document.querySelector("meta[name='csrf-token']");
  var socket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
    params: csrf ? { _csrf_token: csrf.content } : {},
  });
  socket.connect();
  window.liveSocket = socket;
})();
