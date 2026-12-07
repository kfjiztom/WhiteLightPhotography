// Brand configuration for the whole site (showroom, collection and portal).
// brandVariant picks the logo direction: "convergence" (six rays meet and leave as one beam)
// or "observer" (two rings around a dot). Layout, photographs and type are the same for both.
// Change this one value to switch the site. There is no public switch.
window.WL_BRAND = { brandVariant: 'convergence' };

// Developer-only review switch: add ?brand=observer (or ?brand=convergence) to any address.
// The choice lasts for that browser tab only and changes nothing for other visitors.
(function () {
  var cfg = window.WL_BRAND, m = /[?&]brand=(convergence|observer)(?:&|$)/.exec(location.search), v = null;
  try { if (m) sessionStorage.setItem('wl-brand', m[1]); v = sessionStorage.getItem('wl-brand'); } catch (e) {}
  v = (m && m[1]) || v || cfg.brandVariant;
  if (v !== 'convergence' && v !== 'observer') v = 'convergence';
  cfg.active = v;
  document.documentElement.setAttribute('data-brand', v);
  var icons = document.querySelectorAll('link[data-brand-icon]');
  for (var i = 0; i < icons.length; i++) icons[i].href = icons[i].getAttribute('href').replace(/convergence|observer/, v);
})();
