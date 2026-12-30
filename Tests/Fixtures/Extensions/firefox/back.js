browser.browserAction.onClicked.addListener(() => browser.browserAction.setBadgeText({ text: '7' }));
browser.storage.local.set({ history: typeof browser.history?.search });
