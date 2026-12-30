(function(){
if (window.__botbV3) { return; }
window.__botbV3 = true;

function send(obj){
  try{
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.botb){
      window.webkit.messageHandlers.botb.postMessage(obj);
    }
  }catch(err){}
}

function findImage(){
  var el =
    document.querySelector('#botbSpotImage img') ||
    document.querySelector('#botbSpotImage svg') ||
    document.querySelector('#botbSpotImage') ||
    document.querySelector('img[src*=\"spot\"]') ||
    document.querySelector('img[src*=\"ball\"]');
  if (el) { return el; }
  // Last resort: the largest visible raster image on the page whose area
  // exceeds a quarter of the viewport. Never touches nav/icons/avatars.
  var best = null, bestArea = 0;
  var vh = window.innerHeight || 1, vw = window.innerWidth || 1;
  var imgs = document.querySelectorAll('img');
  for (var i = 0; i < imgs.length; i++){
    var im = imgs[i];
    var r = im.getBoundingClientRect();
    if (r.width < 120 || r.height < 120) continue;
    var area = r.width * r.height;
    if (area > bestArea && area > 0.25 * vw * vh){
      bestArea = area; best = im;
    }
  }
  return best;
}

function naturalOf(el){
  if (!el) { return {w:0,h:0}; }
  if (el.tagName === 'IMG' && el.naturalWidth){
    return {w: el.naturalWidth, h: el.naturalHeight};
  }
  var vb = (el.viewBox && el.viewBox.baseVal) ? el.viewBox.baseVal : null;
  if (vb && vb.width && vb.height){ return {w: vb.width, h: vb.height}; }
  if (el.width && el.height){ return {w: el.width, h: el.height}; }
  return {w:0,h:0};
}

function srcOf(el){
  if (!el) { return ''; }
  if (el.tagName === 'IMG'){
    return el.currentSrc || el.src || '';
  }
  // SVG: look for an embedded <image href>
  try{
    var im = el.querySelector('image');
    if (im){
      return im.getAttribute('href') || im.getAttribute('xlink:href') || '';
    }
  }catch(e){}
  return '';
}

var lastKey = '';
var lastBox = '';

function report(){
  try{
    var el = findImage();
    if (!el) { return; }
    var r = el.getBoundingClientRect();
    if (r.width <= 2 || r.height <= 2) { return; }
    // off-screen? still report the box (scroll math is done natively)
    var n = naturalOf(el);
    var s = srcOf(el);
    var key = s + '|' + n.w + 'x' + n.h;
    var boxKey = [r.left.toFixed(1), r.top.toFixed(1), r.width.toFixed(1), r.height.toFixed(1)].join(',');
    if (key !== lastKey){
      lastKey = key;
      send({type:'imgmeta', src:s, nw:n.w, nh:n.h,
            x:r.left, y:r.top, w:r.width, h:r.height});
    } else if (boxKey !== lastBox){
      lastBox = boxKey;
      send({type:'imgbox', x:r.left, y:r.top, w:r.width, h:r.height,
            nw:n.w, nh:n.h, src:s});
    } else {
      // heartbeat so native knows the mapping is still valid
      send({type:'imgtick'});
    }
  }catch(e){}
}

// primary events
window.addEventListener('load',      function(){ setTimeout(report, 300); });
window.addEventListener('resize',    function(){ setTimeout(report, 150); });
window.addEventListener('scroll',    function(){ requestAnimationFrame(report); }, true);
window.addEventListener('DOMContentLoaded', function(){ setTimeout(report, 100); });
document.addEventListener('visibilitychange', function(){ if(!document.hidden){ setTimeout(report, 150); } });

// watch for SPA image swaps (BOTB loads competitions dynamically)
try{
  var mo = new MutationObserver(function(muts){
    for (var i = 0; i < muts.length; i++){
      var m = muts[i];
      if (m.type === 'attributes'){ setTimeout(report, 120); return; }
      if (m.type === 'childList' && m.addedNodes && m.addedNodes.length){
        for (var j = 0; j < m.addedNodes.length; j++){
          var nd = m.addedNodes[j];
          if (nd.nodeType === 1){
            var tag = nd.tagName ? nd.tagName.toUpperCase() : '';
            if (tag === 'IMG' || tag === 'SVG' || (nd.querySelector && nd.querySelector('img,svg'))){
              setTimeout(report, 250); return;
            }
          }
        }
      }
    }
  });
  mo.observe(document.documentElement, {attributes:true, attributeFilter:['src','style','class'], childList:true, subtree:true});
}catch(e){}

// heartbeat keeps the coordinate mapping fresh
setInterval(report, 1500);
setTimeout(report, 60);
})();
