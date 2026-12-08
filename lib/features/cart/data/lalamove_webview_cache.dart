import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

class LalamoveWebViewLease {
  final WebViewController controller;
  final bool isReady;
  final bool fromCache;

  const LalamoveWebViewLease({
    required this.controller,
    required this.isReady,
    required this.fromCache,
  });
}

class _CachedLalamoveEntry {
  final String orderId;
  final String url;
  final WebViewController controller;
  bool isReady = false;
  bool hasError = false;
  bool isAttached = false;
  DateTime lastUsedAt;

  VoidCallback? onPageStarted;
  void Function(int progress)? onProgress;
  VoidCallback? onPageFinished;
  VoidCallback? onMainFrameError;

  _CachedLalamoveEntry({
    required this.orderId,
    required this.url,
    required this.controller,
  }) : lastUsedAt = DateTime.now();

  void clearListeners() {
    onPageStarted = null;
    onProgress = null;
    onPageFinished = null;
    onMainFrameError = null;
    isAttached = false;
  }
}

/// High-performance warm WebView pool & pre-warmer for Customer tracking links.
///
/// - **First-load optimization**: DNS warmup + background `prewarm()` starts loading
///   & styling the Lalamove Share Link while the customer is still waiting on
///   preparing/driver-matched stages.
/// - **2nd+ open optimization**: Re-attaches the already-loaded `WebViewController`
///   immediately (`0ms` spinner) while keeping live driver updates running.
/// - **Strict safety bounds**: Capped at [_maxEntries] active orders (LRU) with a
///   [_idleTtl] expiry and immediate eviction on delivered/cancelled orders.
class LalamoveWebViewCache {
  LalamoveWebViewCache._();
  static final LalamoveWebViewCache instance = LalamoveWebViewCache._();

  static const int _maxEntries = 2;
  static const Duration _idleTtl = Duration(minutes: 15);

  final Map<String, _CachedLalamoveEntry> _entries = {};
  bool _dnsWarmed = false;

  static bool isLalamoveShareUrl(String? rawUrl) {
    final trimmed = rawUrl?.trim() ?? '';
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    return lower.contains('lalamove') ||
        lower.contains('lala.mv') ||
        lower.contains('llm.to');
  }

  /// Pre-resolves Lalamove & Google Maps hostnames once per session to remove
  /// cold DNS lookup delay on the first map load.
  void warmNetworkOnce() {
    if (_dnsWarmed) return;
    _dnsWarmed = true;
    const hosts = [
      'share.lalamove.com',
      'share.sandbox.lalamove.com',
      'maps.googleapis.com',
      'maps.gstatic.com',
    ];
    for (final host in hosts) {
      unawaited(
        InternetAddress.lookup(host).catchError((_) => <InternetAddress>[]),
      );
    }
  }

  /// Strips Lalamove chrome while preserving Lalamove's original rider icon
  /// and native road heading.
  static String buildLalamoveShareCleanJs() {
    return '''
      (function() {
        try {
          if (window.__mytogetherRolledBack) return;

          function markTouched(el) {
            if (!el || !el.dataset || el.dataset.mtTouched === '1') return;
            el.dataset.mtOrigStyle = el.getAttribute('style') || '';
            el.dataset.mtTouched = '1';
          }

          function stopCleaner() {
            if (window.__mytogetherLalamoveObserver) {
              try { window.__mytogetherLalamoveObserver.disconnect(); } catch (_) {}
              window.__mytogetherLalamoveObserver = null;
            }
            if (window.__mytogetherCleanTimer) {
              clearInterval(window.__mytogetherCleanTimer);
              window.__mytogetherCleanTimer = null;
            }
          }

          function restorePureLalamovePage() {
            window.__mytogetherRolledBack = true;
            stopCleaner();
            var st = document.getElementById('mytogether-lalamove-clean-style');
            if (st && st.parentNode) st.parentNode.removeChild(st);
            var touched = document.querySelectorAll('[data-mt-touched="1"]');
            for (var i = 0; i < touched.length; i++) {
              var el = touched[i];
              var orig = el.dataset.mtOrigStyle || '';
              if (orig) {
                el.setAttribute('style', orig);
              } else {
                el.removeAttribute('style');
              }
              delete el.dataset.mtTouched;
              delete el.dataset.mtOrigStyle;
            }
            window.dispatchEvent(new Event('resize'));
          }

          if (!document.getElementById('mytogether-lalamove-clean-style')) {
            var style = document.createElement('style');
            style.id = 'mytogether-lalamove-clean-style';
            style.innerHTML = [
              ':root, html, body { --header-height: 0px !important; margin: 0 !important; padding: 0 !important; overflow: hidden !important; height: 100vh !important; width: 100vw !important; background: #E5E3DF !important; }',
              '#root, #app, #__next, body > div { margin: 0 !important; padding: 0 !important; padding-top: 0px !important; top: 0px !important; height: 100vh !important; max-height: 100vh !important; width: 100vw !important; overflow: hidden !important; background: transparent !important; transform: none !important; }',
              '.slider-panel-overlay { top: 0px !important; inset: 0 !important; }',
              'header, nav, [role="banner"], #onetrust-consent-sdk, #ot-sdk-btn-floating, [class*="download-banner"], [class*="DownloadBanner"], [class*="app-banner"], [class*="AppBanner"], [class*="open-app"], [class*="OpenApp"], [class*="promo"], [class*="Promo"], [class*="Header"], [class*="Navbar"], [class*="TopBar"] { display: none !important; height: 0 !important; min-height: 0 !important; max-height: 0 !important; padding: 0 !important; margin: 0 !important; overflow: hidden !important; }'
            ].join(' ');
            (document.head || document.documentElement).appendChild(style);
          }

          function findMapRoot() {
            return document.querySelector('.gm-style') ||
                   document.querySelector('.mapboxgl-map') ||
                   document.querySelector('.leaflet-container') ||
                   document.querySelector('[aria-label="Map"]') ||
                   document.querySelector('[class*="google-map"]') ||
                   document.querySelector('[class*="MapContainer"]') ||
                   document.querySelector('canvas');
          }

          function cleanLalamoveChrome() {
            if (window.__mytogetherRolledBack) return;
            var changed = false;
            var vh = window.innerHeight || 800;
            var mapEl = findMapRoot();

            if (mapEl) {
              var mapWrapper = (mapEl.classList && mapEl.classList.contains('gm-style') && mapEl.parentElement)
                  ? mapEl.parentElement
                  : mapEl;

              var anc = mapWrapper.parentElement;
              while (anc && anc !== document.documentElement) {
                var acs = window.getComputedStyle(anc);
                if (acs.transform && acs.transform !== 'none') {
                  markTouched(anc);
                  anc.style.setProperty('transform', 'none', 'important');
                  changed = true;
                }
                if (acs.contain && acs.contain !== 'none') {
                  markTouched(anc);
                  anc.style.setProperty('contain', 'none', 'important');
                }
                if (acs.filter && acs.filter !== 'none') {
                  markTouched(anc);
                  anc.style.setProperty('filter', 'none', 'important');
                }
                if (anc.style.getPropertyValue('padding-top') !== '0px' || anc.style.getPropertyValue('height') !== '100vh') {
                  markTouched(anc);
                  anc.style.setProperty('padding-top', '0px', 'important');
                  anc.style.setProperty('margin-top', '0px', 'important');
                  anc.style.setProperty('top', '0px', 'important');
                  anc.style.setProperty('height', '100vh', 'important');
                  anc.style.setProperty('min-height', '100vh', 'important');
                  anc.style.setProperty('max-height', '100vh', 'important');
                }
                anc = anc.parentElement;
              }

              var mwRect = mapWrapper.getBoundingClientRect();
              if (mwRect.top > 1 || mwRect.height < vh - 2 || mapWrapper.style.getPropertyValue('position') !== 'fixed') {
                markTouched(mapWrapper);
                mapWrapper.style.setProperty('position', 'fixed', 'important');
                mapWrapper.style.setProperty('inset', '0px', 'important');
                mapWrapper.style.setProperty('top', '0px', 'important');
                mapWrapper.style.setProperty('left', '0px', 'important');
                mapWrapper.style.setProperty('right', '0px', 'important');
                mapWrapper.style.setProperty('bottom', '0px', 'important');
                mapWrapper.style.setProperty('width', '100vw', 'important');
                mapWrapper.style.setProperty('height', '100vh', 'important');
                mapWrapper.style.setProperty('min-height', '100vh', 'important');
                mapWrapper.style.setProperty('max-height', '100vh', 'important');
                mapWrapper.style.setProperty('margin', '0px', 'important');
                mapWrapper.style.setProperty('padding', '0px', 'important');
                mapWrapper.style.setProperty('transform', 'none', 'important');
                mapWrapper.style.setProperty('z-index', '1', 'important');
                changed = true;
              }

              if (mapEl !== mapWrapper) {
                var meRect = mapEl.getBoundingClientRect();
                if (meRect.top > 1 || meRect.height < vh - 2) {
                  markTouched(mapEl);
                  mapEl.style.setProperty('top', '0px', 'important');
                  mapEl.style.setProperty('height', '100vh', 'important');
                  mapEl.style.setProperty('width', '100vw', 'important');
                  changed = true;
                }
              }

              var candidates = document.querySelectorAll('body div, body section, body aside');
              for (var i = 0; i < candidates.length; i++) {
                var el = candidates[i];
                if (!el || el === mapEl || el.contains(mapEl) || mapEl.contains(el)) continue;
                if (el.style.getPropertyValue('display') === 'none') continue;
                var rect = el.getBoundingClientRect();
                if (rect.width === 0 && rect.height === 0) continue;

                var txt = (el.innerText || '').trim();
                var isPromoOrHeader =
                  /ลงทะเบียน|รับของรางวัล|Sign up|Download|Get the app|LALAMOVE/i.test(txt) &&
                  rect.top < 160 && rect.height < 180;
                var isFloatingStatusCard =
                  rect.top < 260 && rect.height > 40 && rect.height < 260 &&
                  (/จุดส่งสินค้า|จุดรับสินค้า|กำลังไปที่|จะถึงใน|Drop-off|Pick-up|Arriving|Picking up|Heading|Assigning|Finding/i.test(txt));
                var isDuplicateBottomDrawer =
                  rect.bottom >= vh - 30 && rect.top > vh * 0.35 && rect.height > 60;
                var isTopBrandOrSpacer =
                  rect.top <= 100 && rect.bottom <= 150 && rect.height <= 140;

                if (isPromoOrHeader || isFloatingStatusCard || isDuplicateBottomDrawer || isTopBrandOrSpacer) {
                  markTouched(el);
                  el.style.setProperty('display', 'none', 'important');
                  el.style.setProperty('visibility', 'hidden', 'important');
                  el.style.setProperty('height', '0px', 'important');
                  el.style.setProperty('min-height', '0px', 'important');
                  el.style.setProperty('pointer-events', 'none', 'important');
                  changed = true;
                }
              }
            }

            if (changed) {
              window.dispatchEvent(new Event('resize'));
            }
          }

          function runHealthCheck(stopAfter) {
            if (window.__mytogetherRolledBack) return;
            var mapEl = findMapRoot();
            var vw = window.innerWidth || 360;
            var vh = window.innerHeight || 800;
            var healthy = false;
            if (mapEl) {
              var cs = window.getComputedStyle(mapEl);
              var mr = mapEl.getBoundingClientRect();
              healthy = cs.display !== 'none' &&
                        cs.visibility !== 'hidden' &&
                        mr.width >= vw * 0.7 &&
                        mr.height >= vh * 0.35;
            }
            if (!healthy) {
              restorePureLalamovePage();
              return;
            }
            if (stopAfter) {
              stopCleaner();
            }
          }

          cleanLalamoveChrome();
          if (!window.__mytogetherLalamoveInit) {
            window.__mytogetherLalamoveInit = true;
            var throttleTimer = null;
            var obs = new MutationObserver(function(mutations) {
              if (window.__mytogetherRolledBack) return;
              var mapEl = findMapRoot();
              if (mapEl) {
                var hasExternalMutation = false;
                for (var m = 0; m < mutations.length; m++) {
                  var target = mutations[m].target;
                  if (!target || !mapEl.contains(target)) {
                    hasExternalMutation = true;
                    break;
                  }
                }
                if (!hasExternalMutation) return;
              }
              if (throttleTimer) return;
              throttleTimer = setTimeout(function() {
                throttleTimer = null;
                cleanLalamoveChrome();
              }, 250);
            });
            obs.observe(document.body || document.documentElement, { childList: true, subtree: true });
            window.__mytogetherLalamoveObserver = obs;

            var ticks = 0;
            window.__mytogetherCleanTimer = setInterval(function() {
              cleanLalamoveChrome();
              ticks++;
              if (ticks >= 20) {
                clearInterval(window.__mytogetherCleanTimer);
                window.__mytogetherCleanTimer = null;
              }
            }, 450);

            setTimeout(function() { runHealthCheck(false); }, 4500);
            setTimeout(function() { runHealthCheck(true); }, 10000);
          }
        } catch (e) {
          try {
            var st = document.getElementById('mytogether-lalamove-clean-style');
            if (st && st.parentNode) st.parentNode.removeChild(st);
          } catch (_) {}
        }
      })();
    ''';
  }

  void prewarm({
    required String orderId,
    required String trackingUrl,
  }) {
    final cleanId = orderId.trim();
    final cleanUrl = trackingUrl.trim();
    if (cleanId.isEmpty || !isLalamoveShareUrl(cleanUrl)) return;

    warmNetworkOnce();
    _purgeExpired();

    final existing = _entries[cleanId];
    if (existing != null && existing.url == cleanUrl && !existing.hasError) {
      existing.lastUsedAt = DateTime.now();
      return;
    }

    if (existing != null && !existing.isAttached) {
      _disposeEntry(existing);
      _entries.remove(cleanId);
    } else if (existing != null && existing.isAttached) {
      return;
    }

    _evictOverflowIfNeeded();
    _createAndLoadEntry(orderId: cleanId, url: cleanUrl, attached: false);
  }

  LalamoveWebViewLease acquire({
    required String orderId,
    required String trackingUrl,
    VoidCallback? onPageStarted,
    void Function(int progress)? onProgress,
    VoidCallback? onPageFinished,
    VoidCallback? onMainFrameError,
  }) {
    final cleanId = orderId.trim();
    final cleanUrl = trackingUrl.trim();
    warmNetworkOnce();
    _purgeExpired();

    final existing = _entries[cleanId];
    if (existing != null && existing.url == cleanUrl && !existing.hasError) {
      existing.lastUsedAt = DateTime.now();
      existing.isAttached = true;
      existing.onPageStarted = onPageStarted;
      existing.onProgress = onProgress;
      existing.onPageFinished = onPageFinished;
      existing.onMainFrameError = onMainFrameError;

      if (existing.isReady) {
        unawaited(
          existing.controller
              .runJavaScript('${buildLalamoveShareCleanJs()}\nwindow.dispatchEvent(new Event("resize"));')
              .catchError((_) {}),
        );
      }

      return LalamoveWebViewLease(
        controller: existing.controller,
        isReady: existing.isReady,
        fromCache: true,
      );
    }

    if (existing != null) {
      _disposeEntry(existing);
      _entries.remove(cleanId);
    }

    _evictOverflowIfNeeded();
    final entry = _createAndLoadEntry(
      orderId: cleanId,
      url: cleanUrl,
      attached: true,
      onPageStarted: onPageStarted,
      onProgress: onProgress,
      onPageFinished: onPageFinished,
      onMainFrameError: onMainFrameError,
    );

    return LalamoveWebViewLease(
      controller: entry.controller,
      isReady: false,
      fromCache: false,
    );
  }

  void detach(String orderId) {
    final entry = _entries[orderId.trim()];
    if (entry == null) return;
    entry.clearListeners();
    entry.lastUsedAt = DateTime.now();
  }

  void evict(String orderId) {
    final entry = _entries.remove(orderId.trim());
    if (entry != null) {
      _disposeEntry(entry);
    }
  }

  void clearAll() {
    for (final entry in _entries.values) {
      _disposeEntry(entry);
    }
    _entries.clear();
  }

  _CachedLalamoveEntry _createAndLoadEntry({
    required String orderId,
    required String url,
    required bool attached,
    VoidCallback? onPageStarted,
    void Function(int progress)? onProgress,
    VoidCallback? onPageFinished,
    VoidCallback? onMainFrameError,
  }) {
    late _CachedLalamoveEntry entry;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFE5E3DF));

    final isLalamoveShare = isLalamoveShareUrl(url);
    entry = _CachedLalamoveEntry(
      orderId: orderId,
      url: url,
      controller: controller,
    )
      ..isAttached = attached
      ..onPageStarted = onPageStarted
      ..onProgress = onProgress
      ..onPageFinished = onPageFinished
      ..onMainFrameError = onMainFrameError;

    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (_) {
          entry.isReady = false;
          entry.hasError = false;
          if (isLalamoveShare) {
            unawaited(
              controller.runJavaScript(buildLalamoveShareCleanJs()).catchError((_) {}),
            );
          }
          entry.onPageStarted?.call();
        },
        onProgress: (progress) {
          if (progress >= 20 && isLalamoveShare) {
            unawaited(
              controller.runJavaScript(buildLalamoveShareCleanJs()).catchError((_) {}),
            );
          }
          if (progress >= 80) {
            entry.isReady = true;
          }
          entry.onProgress?.call(progress);
        },
        onPageFinished: (_) {
          entry.isReady = true;
          if (isLalamoveShare) {
            unawaited(
              controller.runJavaScript(buildLalamoveShareCleanJs()).catchError((_) {}),
            );
          }
          entry.onPageFinished?.call();
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame != true) return;
          entry.hasError = true;
          entry.isReady = false;
          final cb = entry.onMainFrameError;
          _entries.remove(orderId);
          _disposeEntry(entry);
          cb?.call();
        },
        onNavigationRequest: (request) {
          final targetUri = Uri.tryParse(request.url);
          if (targetUri == null) return NavigationDecision.prevent;
          if (targetUri.scheme == 'http' || targetUri.scheme == 'https') {
            return NavigationDecision.navigate;
          }
          if (targetUri.scheme == 'tel') {
            launchUrl(targetUri).catchError((_) => false);
          }
          return NavigationDecision.prevent;
        },
      ),
    );

    _entries[orderId] = entry;
    final uri = Uri.tryParse(url);
    if (uri != null && uri.hasScheme) {
      controller.loadRequest(uri);
    }
    return entry;
  }

  void _purgeExpired() {
    final now = DateTime.now();
    final expiredIds = _entries.entries
        .where((e) => !e.value.isAttached && now.difference(e.value.lastUsedAt) > _idleTtl)
        .map((e) => e.key)
        .toList();
    for (final id in expiredIds) {
      evict(id);
    }
  }

  void _evictOverflowIfNeeded() {
    while (_entries.length >= _maxEntries) {
      _CachedLalamoveEntry? lru;
      for (final candidate in _entries.values) {
        if (candidate.isAttached) continue;
        if (lru == null || candidate.lastUsedAt.isBefore(lru.lastUsedAt)) {
          lru = candidate;
        }
      }
      if (lru == null) break;
      evict(lru.orderId);
    }
  }

  void _disposeEntry(_CachedLalamoveEntry entry) {
    entry.clearListeners();
    unawaited(
      entry.controller.loadRequest(Uri.parse('about:blank')).catchError((_) {}),
    );
  }
}
