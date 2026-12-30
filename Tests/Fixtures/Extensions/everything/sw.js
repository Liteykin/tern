'use strict';
importScripts('inner.js');
// Remembers what it is told, for the self-test to ask.
const note = async (...what) => {
  const { seen = [] } = await chrome.storage.session.get('seen');
  seen.push(what);
  await chrome.storage.session.set({ seen });
};
let line = Promise.resolve();
const later = (name) => (...args) => { line = line.then(() => note(name, ...args.map((a) => { try { return JSON.parse(JSON.stringify(a ?? null)); } catch { return null; } }))); };
for (const [space, events] of Object.entries({
  notifications: ['onClicked', 'onClosed', 'onButtonClicked'], history: ['onVisited'], bookmarks: ['onCreated', 'onRemoved'], downloads: ['onCreated', 'onChanged'],
  webNavigation: ['onHistoryStateUpdated', 'onReferenceFragmentUpdated', 'onCreatedNavigationTarget'],
  omnibox: ['onInputStarted', 'onInputEntered', 'onInputCancelled'], idle: ['onStateChanged'], sidePanel: ['onOpened', 'onClosed'], commands: ['onCommand'], tabs: ['onUpdated'],
})) for (const e of events) chrome[space][e].addListener(later(`${space}.${e}`));
chrome.omnibox.onInputChanged.addListener((text, suggest) => suggest([{ content: text + ' tides', description: `<match>${text}</match> tides` }]));
chrome.runtime.onInstalled.addListener(({ reason, previousVersion }) => {
  later('installed')(reason === chrome.runtime.OnInstalledReason.INSTALL, previousVersion ?? '');
  chrome.contextMenus.create({ id: 'one', title: 'From the test', contexts: ['all', 'launcher'] });
});
chrome.runtime.onMessage.addListener((m, from, answer) => {
  if (m.ask === 'seen') { line.then(() => chrome.storage.session.get('seen')).then(({ seen = [] }) => answer(seen)); return true; }
  if (m.ask === 'inner') answer(globalThis.inner);
  if (m.ask === 'error') chrome.notifications.create('x', {}, () => answer(chrome.runtime.lastError?.message ?? 'none'));
  return true;
});
chrome.runtime.onMessageExternal.addListener((m, from, answer) => answer(`outside: ${m}`));
