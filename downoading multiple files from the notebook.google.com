
//For downoading multiple files from the notebook.google.com 
(async () => {
  const DELAY_MS = 5000; // 5 seconds between each download
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  window.stopDownloads = false;
  window.capturedDownloads = [];

  // Intercept window.open so Brave's popup blocker doesn't stop downloads #2-#29
  const origWindowOpen = window.open;
  let lastCapturedUrl = null;

  window.open = function (url) {
    if (url && String(url).includes('contribution.usercontent.google.com/download')) {
      lastCapturedUrl = String(url);
      return null;
    }
    return origWindowOpen.apply(this, arguments);
  };

  // Download via hidden <a> tag (bypasses frame-src CSP)
  const downloadViaAnchor = (url, filename) => {
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    a.rel = 'noopener';
    document.body.appendChild(a);
    a.click();
    a.remove();
  };

  const triggerHover = (el) => {
    const opts = { bubbles: true, cancelable: true, view: window };
    el.dispatchEvent(new MouseEvent('mouseover', opts));
    el.dispatchEvent(new MouseEvent('mouseenter', { ...opts, bubbles: false }));
  };

  const getStudioItems = () => {
    const openButtons = Array.from(
      document.querySelectorAll('button[data-testid="artifact-open-button"]')
    );
    return openButtons.map((openBtn, index) => {
      let row = openBtn.parentElement;
      let moreBtn = null;
      for (let depth = 0; depth < 6 && row; depth++) {
        const candidates = Array.from(row.querySelectorAll('button')).filter(
          (b) => b !== openBtn && b.getAttribute('data-testid') !== 'artifact-open-button'
        );
        if (candidates.length > 0) {
          moreBtn =
            candidates.find((b) => {
              const icon = (b.querySelector('mat-icon')?.textContent || '').trim();
              const aria = (b.getAttribute('aria-label') || '').toLowerCase();
              return icon === 'more_vert' || aria.includes('more') || aria.includes('option') || aria.includes('menu');
            }) || candidates[candidates.length - 1];
          break;
        }
        row = row.parentElement;
      }
      const rawText = (row?.innerText || openBtn.innerText || '')
        .replace(/visual_layout/g, '')
        .replace(/Unread/gi, '')
        .replace(/\s+/g, ' ')
        .trim();
      const title = rawText.split('30 sources')[0].trim() || `Item ${index + 1}`;
      return { row: row || openBtn, moreBtn, title };
    });
  };

  const forceCloseMenu = async () => {
    for (let i = 0; i < 6; i++) {
      const backdrop = document.querySelector('.cdk-overlay-backdrop');
      if (!backdrop && document.querySelectorAll('.cdk-overlay-pane').length === 0) return;
      if (backdrop) backdrop.click();
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      await sleep(200);
    }
  };

  const findDownloadButton = () => {
    const panes = Array.from(document.querySelectorAll('.cdk-overlay-pane'));
    const activePane = panes[panes.length - 1];
    if (!activePane) return null;
    const menuItems = Array.from(
      activePane.querySelectorAll('button[mat-menu-item], button.mat-mdc-menu-item, [role="menuitem"]')
    );
    return (
      menuItems.find((m) => {
        const icon = (m.querySelector('mat-icon')?.textContent || '').trim();
        const text = (m.textContent || '').toLowerCase();
        return icon === 'save_alt' || text.includes('download');
      }) || (menuItems.length >= 3 ? menuItems[2] : null)
    );
  };

  try {
    await forceCloseMenu();
    const total = getStudioItems().length;
    console.log(`Found ${total} Studio items. Starting downloads...`);

    for (let i = 0; i < total; i++) {
      if (window.stopDownloads) {
        console.log('Stopped by user.');
        break;
      }

      const item = getStudioItems()[i];
      if (!item || !item.moreBtn) {
        console.warn(`[${i + 1}/${total}] Missing item/button, skipping.`);
        continue;
      }

      lastCapturedUrl = null;
      await forceCloseMenu();

      item.row.scrollIntoView({ behavior: 'auto', block: 'center' });
      await sleep(250);
      triggerHover(item.row);
      await sleep(250);

      item.moreBtn.click();

      let dlBtn = null;
      for (let t = 0; t < 15; t++) {
        await sleep(200);
        dlBtn = findDownloadButton();
        if (dlBtn) break;
      }

      if (!dlBtn) {
        console.error(`[${i + 1}/${total}] FAILED to open Download menu: ${item.title}`);
        continue;
      }

      dlBtn.click();

      // Wait up to 2s for window.open(url) to be captured
      for (let t = 0; t < 10 && !lastCapturedUrl; t++) {
        await sleep(200);
      }

      if (lastCapturedUrl) {
        const safeName = item.title.replace(/[\\/:*?"<>|]/g, '-').trim();
        window.capturedDownloads.push({ index: i + 1, title: item.title, url: lastCapturedUrl });
        console.log(`[${i + 1}/${total}] Downloading: ${item.title}`);
        downloadViaAnchor(lastCapturedUrl, `${safeName}.html`);
      } else {
        console.error(`[${i + 1}/${total}] No download URL captured for: ${item.title}`);
      }

      if (i < total - 1) {
        console.log(`  Waiting ${DELAY_MS / 1000}s...`);
        await sleep(DELAY_MS);
      }
    }
  } finally {
    window.open = origWindowOpen;
    console.log(
      `Done! Captured ${window.capturedDownloads.length} URL(s). Run copy(window.capturedDownloads.map(d => d.url).join('\\n')) to copy all links.`
    );
  }
})();
