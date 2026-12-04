// Loaded without side effects. Explicit simulation only, never PushManager,
// Notification.requestPermission, subscription, network destination or payload.
globalThis.sctRequestSimulatedWakeup = async function () {
  if (globalThis.location?.hostname !== '127.0.0.1' ||
      !globalThis.isSecureContext || !navigator.serviceWorker) return false;
  let registration, channel, timer;
  try {
    const script = new URL('sct-push-simulation/sw.js', document.baseURI);
    const scope = new URL('sct-push-simulation/', document.baseURI);
    if (script.origin !== location.origin || scope.origin !== location.origin) return false;
    registration = await navigator.serviceWorker.register(script.href, { scope: scope.href });
    if (!registration.active) {
      const worker = registration.installing || registration.waiting;
      if (!worker) return false;
      await new Promise(resolve => {
        const finish = () => { if (worker.state === 'activated' || worker.state === 'redundant') { clearTimeout(timer); worker.removeEventListener('statechange', finish); resolve(); } };
        timer = setTimeout(() => { worker.removeEventListener('statechange', finish); resolve(); }, 4000);
        worker.addEventListener('statechange', finish);
        finish();
      });
    }
    const active = registration.active;
    if (!active || active.scriptURL !== script.href) return false;
    channel = new MessageChannel();
    return await new Promise(resolve => {
      timer = setTimeout(() => resolve(false), 3000);
      channel.port1.onmessage = event => {
        const value = event.data;
        resolve(value !== null && typeof value === 'object' &&
          Object.keys(value).length === 1 && value.kind === 'SCT_WAKEUP_SIMULATED');
      };
      active.postMessage({kind: 'SCT_SIMULATE_WAKEUP'}, [channel.port2]);
    });
  } catch (_) { return false; }
  finally {
    clearTimeout(timer);
    channel?.port1.close();
    channel?.port2.close();
    // Only our narrow scope, never Flutter's root service worker.
    if (registration) { try { await registration.unregister(); } catch (_) {} }
  }
};
