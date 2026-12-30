/// The script that runs ahead of an extension's own code. Chrome has features that WebKit does not, and extensions stop
/// working at the first one they miss. This fills them in: some here, most by asking Tern. What neither can do is there
/// too and says so when used, the way Chrome reports a refusal.
///
/// WebKit's own objects have to stay in place, because it delivers events through them. So it only adds to them.
package enum ExtensionBridge {
    package static let script = #"""
        ((about) => {
          const root = globalThis.browser ?? globalThis.chrome, native = root?.runtime?.sendNativeMessage?.bind(root.runtime);
          if (!native || globalThis.ternBridge) return;
          // WebKit makes its objects anew when nobody holds them, without what was added. So all of them are held here.
          const held = [root, ...Object.keys(root).map((k) => { try { return root[k]; } catch { return null; } })];
          Object.defineProperty(globalThis, 'ternBridge', { value: held });
          const runtime = root.runtime, may = (p) => p === null || about.permissions.includes(p) || granted.has(p);
          const granted = new Set();
          const isBackground = typeof document === 'undefined' || location.pathname === '/' + about.background;

          // Asking Tern
          const plain = (v) => v === undefined ? null : JSON.parse(JSON.stringify(v, (_, x) => x instanceof RegExp ? x.source : x) ?? 'null');
          const call = async (name, args) => {
            const answer = await native('tern', { call: name, args: plain(args) });
            if (answer?.error) throw new Error(answer.error);
            return answer?.value ?? undefined;
          };
          // Chrome's functions give a promise, or call back when they are handed a function. A failure is then in lastError,
          // which only WebKit itself can set.
          const both = (work) => function (...args) {
            const done = typeof args.at(-1) === 'function' ? args.pop() : null, result = (async () => work(...args))();
            if (!done) return result;
            result.then((v) => done(v), (e) => native('tern', { fail: String(e?.message ?? e) }, () => done()));
          };

          // What goes wrong is listed in Tern's settings, for people who write extensions.
          const report = (e, at) => native('tern', { fault: `${e?.message ?? e}${at ?? ''}`.slice(0, 500), page: isBackground ? '' : location.pathname }).catch(() => {});
          addEventListener('error', (e) => { if (e.message) report(e.error ?? e.message, e.filename ? ` (${e.filename.replace(runtime.getURL(''), '')}:${e.lineno})` : ''); });
          addEventListener('unhandledrejection', (e) => report(e.reason));

          // Events
          const heard = new Map(), early = new Map();
          let port, isTelling = false;
          const tell = () => {
            if (isTelling) return;
            isTelling = true;
            queueMicrotask(() => {
              isTelling = false;
              const events = [...heard].filter(([, all]) => all.size).map(([name]) => name);
              if (isBackground) return native('tern', { listen: events }).catch(() => {});
              if (!port) {
                port = runtime.connectNative('tern');
                port.onMessage.addListener(({ event, args }) => emit(event, args));
                port.onDisconnect.addListener(() => { port = null; });
              }
              port.postMessage({ listen: events });
            });
          };
          const emit = (name, args = []) => {
            if (name === 'permissions.granted') return args.forEach((p) => granted.add(p));
            const all = heard.get(name);
            // Something may happen before the script that wants to know has been read to its end.
            if (!all?.size) return void early.set(name, [...early.get(name) ?? [], args]);
            for (const f of all ?? []) {
              try {
                const extra = name === 'omnibox.onInputChanged' ? [(all) => call('omnibox.suggest', [args[0], all])] : [];
                const said = f(...args, ...extra);
                if (said instanceof Promise) said.catch(report);
              } catch (e) { report(e); }
            }
          };
          const event = (name) => {
            const all = new Set(), rules = [];
            heard.set(name, all);
            return {
              addListener(f) {
                if (typeof f !== 'function') return;
                all.add(f);
                tell();
                const late = early.get(name);
                if (late && early.delete(name)) queueMicrotask(() => late.forEach((args) => emit(name, args)));
              },
              removeListener(f) { all.delete(f); tell(); },
              hasListener: (f) => all.has(f), hasListeners: () => all.size > 0,
              addRules: both((r) => { rules.push(...r); return r; }), getRules: both(() => rules), removeRules: both(() => { rules.length = 0; }),
            };
          };
          // Changes what listeners of one of WebKit's own events are given.
          const through = (real, change) => {
            const wrapped = new Map(), add = real.addListener.bind(real), remove = real.removeListener.bind(real);
            real.addListener = (f, ...filters) => { const g = (...args) => change(f, args); wrapped.set(f, g); add(g, ...filters); };
            real.removeListener = (f) => { remove(wrapped.get(f) ?? f); wrapped.delete(f); };
            real.hasListener = (f) => wrapped.has(f);
            held.push(real);
            return add;
          };
          // A sleeping extension is woken with a command of its own, and then asks what happened.
          const collect = () => native('tern', { events: true }).then((all) => all?.forEach(([name, args]) => emit(name, args))).catch(() => {});
          if (root.commands?.onCommand) {
            const listen = through(root.commands.onCommand, (f, args) => { if (args[0] !== about.wake) return f(...args); });
            if (isBackground) listen((name) => { if (name === about.wake) collect(); });
            const list = root.commands.getAll.bind(root.commands);
            root.commands.getAll = both(async () => (await list()).filter((c) => c.name !== about.wake));
          }

          // Events that follow from others: they begin to watch once somebody listens.
          const derived = (watch) => {
            const all = new Set();
            let isWatching = false;
            return {
              addListener(f) {
                all.add(f);
                if (!isWatching) watch((details) => { for (const f of all) { try { f(details); } catch (e) { report(e); } } });
                isWatching = true;
              },
              removeListener(f) { all.delete(f); }, hasListener: (f) => all.has(f), hasListeners: () => all.size > 0,
            };
          };

          // WebKit also calls it an installation when an extension is switched on again. Tern knows better.
          if (runtime.onInstalled) {
            const { addListener, removeListener, hasListener } = event('runtime.onInstalled');
            held.push(Object.assign(runtime.onInstalled, { addListener, removeListener, hasListener }));
          }

          // Building features
          const names = (...values) => Object.freeze(Object.fromEntries(values.map((v) => [v.replace(/([a-z])([A-Z])/g, '$1_$2').replace(/\W/g, '_').toUpperCase(), v])));
          const add = (space, parts) => {
            for (const [k, v] of Object.entries(parts)) { try { if (space[k] === undefined) space[k] = v; } catch {} }
            return space;
          };
          const feature = (path, { needs = path, methods = '', events = '', more = {} }) => {
            if (!may(needs)) return;
            let space = root;
            for (const part of path.split('.')) { if (space[part] === undefined) space[part] = {}; space = space[part]; }
            const list = (t) => t.split(' ').filter(Boolean);
            add(space, more);
            add(space, Object.fromEntries(list(methods).map((m) => [m, both((...args) => call(`${path}.${m}`, args))])));
            for (const e of list(events)) if (space[e] === undefined) space[e] = event(`${path}.${e}`);
            return space;
          };
          const setting = (value = null) => ({
            get: both(() => ({ value, levelOfControl: 'not_controllable' })), set: both(() => {}), clear: both(() => {}), onChange: event('settings.onChange'),
          });
          const settings = (values) => Object.fromEntries(Object.entries(values).map(([k, v]) => [k, setting(v)]));
          // WebKit numbers its tabs. Tern finds them by their place.
          const place = (t) => ({ index: t.index, url: t.url ?? '', windowId: t.windowId });
          const placed = async (id) => {
            const t = id === undefined || id === null ? (await root.tabs.query({ active: true, currentWindow: true }))[0] : await root.tabs.get(id);
            return t ? place(t) : null;
          };
          // What WebKit does not say about a tab
          if (root.tabs?.query) {
            const usual = { groupId: -1, splitViewId: -1, discarded: false, frozen: false, autoDiscardable: true };
            const query = root.tabs.query.bind(root.tabs), get = root.tabs.get.bind(root.tabs);
            const full = async (tabs) => {
              const more = tabs.length ? await call('tabs.about', [tabs.map(place)]).catch(() => null) : [];
              return tabs.map((t, n) => ({ ...usual, ...t, ...more?.[n] }));
            };
            root.tabs.query = both(async (wanted = {}) => {
              const all = Object.entries(wanted), own = all.filter(([k]) => k in usual);
              return (await full(await query(Object.fromEntries(all.filter(([k]) => !(k in usual)))))).filter((t) => own.every(([k, v]) => t[k] === v));
            });
            root.tabs.get = both(async (id) => (await full([await get(id)]))[0]);
            through(root.tabs.onCreated, (f, [tab]) => f({ ...usual, ...tab }));
            through(root.tabs.onUpdated, (f, [id, change, tab]) => f(id, change, { ...usual, ...tab }));
          }

          // What WebKit has, with what it leaves out
          const kinds = ['main_frame', 'sub_frame', 'stylesheet', 'script', 'image', 'font', 'object', 'xmlhttprequest', 'ping', 'csp_report', 'media', 'websocket', 'other'];
          feature('runtime', { needs: null, methods: 'restart restartAfterDelay', events: 'onSuspend onSuspendCanceled onUpdateAvailable onBrowserUpdateAvailable onRestartRequired',
            more: {
              OnInstalledReason: names('install', 'update', 'chrome_update', 'shared_module_update'), PlatformOs: names('mac', 'win', 'android', 'cros', 'linux', 'openbsd'),
              PlatformArch: names('arm', 'arm64', 'x86-32', 'x86-64', 'mips', 'mips64'), RequestUpdateCheckStatus: names('throttled', 'no_update', 'update_available'),
              ContextType: names('TAB', 'POPUP', 'BACKGROUND', 'OFFSCREEN_DOCUMENT', 'SIDE_PANEL', 'DEVELOPER_TOOLS'),
              OnRestartRequiredReason: names('app_update', 'os_update', 'periodic'),
              requestUpdateCheck: both(() => ({ status: 'no_update' })),
              getContexts: both(async (filter = {}) => {
                const is = (t) => !filter.contextTypes || filter.contextTypes.includes(t), all = [];
                const make = (contextType, documentUrl) => ({ contextType, documentUrl, contextId: contextType, incognito: false, tabId: -1, windowId: -1, frameId: 0 });
                if (is('BACKGROUND')) all.push(make('BACKGROUND'));
                if (is('OFFSCREEN_DOCUMENT') && await root.offscreen?.hasDocument?.()) all.push(make('OFFSCREEN_DOCUMENT', filter.documentUrls?.[0]));
                if (is('SIDE_PANEL') && await call('sidePanel.isOpen', [])) all.push(make('SIDE_PANEL', filter.documentUrls?.[0]));
                return all;
              }),
            } });
          feature('tabs', { needs: null, methods: 'highlight getZoomSettings setZoomSettings', events: 'onZoomChange onHighlighted onSelectionChanged', more: {
            TabStatus: names('unloaded', 'loading', 'complete'), MutedInfoReason: names('user', 'capture', 'extension'), WindowType: names('normal', 'popup', 'panel', 'app', 'devtools'),
            ZoomSettingsMode: names('automatic', 'manual', 'disabled'), ZoomSettingsScope: names('per-origin', 'per-tab'), TAB_INDEX_NONE: -1, SPLIT_VIEW_ID_NONE: -1,
            MAX_CAPTURE_VISIBLE_TAB_CALLS_PER_SECOND: 2,
            discard: both(async (id) => { await call('tabs.discard', [await placed(id)]); return root.tabs.get(id); }),
            group: both(async ({ tabIds, groupId, createProperties }) => call('tabs.group', [await Promise.all([tabIds].flat().map(placed)), groupId ?? null, createProperties ?? null])),
            ungroup: both(async (ids) => call('tabs.ungroup', [await Promise.all([ids].flat().map(placed))])),
          } });
          if (may('webNavigation') && root.webNavigation) {
            const nav = root.webNavigation;
            const details = (tabId, url) => ({ tabId, url, frameId: 0, parentFrameId: -1, processId: -1, timeStamp: Date.now(), frameType: 'outermost_frame', documentLifecycle: 'active', transitionType: 'link', transitionQualifiers: [] });
            for (const name of ['onBeforeNavigate', 'onCommitted', 'onDOMContentLoaded', 'onCompleted', 'onErrorOccurred']) {
              if (nav[name]) through(nav[name], (f, [d]) => f({ ...details(d.tabId, d.url), frameType: d.frameId ? 'sub_frame' : 'outermost_frame', ...d }));
            }
            // Asking about a tab that is gone or asleep is no mistake in Chrome.
            for (const [name, nothing] of [['getFrame', null], ['getAllFrames', []]]) { const ask = nav[name].bind(nav); nav[name] = both((o) => ask(o).catch(() => nothing)); }
            // A page that changes its address without loading: only the part after the # or, as web apps do, any part.
            // Every load says which address it brought, so any other address is one the page went to by itself.
            // Time is no guide: a sleeping extension hears everything it missed at once.
            const moved = (wantsHash) => derived((found) => {
              const last = new Map();
              nav.onCommitted.addListener((d) => { if (d.frameId === 0) last.set(d.tabId, d.url); });
              root.tabs.onUpdated.addListener((id, change, tab) => {
                const url = change.url ?? (change.status === 'complete' ? tab.url : undefined);
                if (!url || tab.status === 'loading') return;
                setTimeout(() => {
                  const old = last.get(id);
                  if (old === url) return;
                  last.set(id, url);
                  // Nothing is known of a page that was there first, unless it has moved just now.
                  if (old === undefined && !change.url) return;
                  if ((old?.split('#')[0] === url.split('#')[0]) === wantsHash) found(details(id, url));
                }, 50);
              });
            });
            add(nav, {
              onHistoryStateUpdated: moved(false), onReferenceFragmentUpdated: moved(true), onTabReplaced: derived(() => {}),
              onCreatedNavigationTarget: derived((found) => root.tabs.onCreated.addListener((tab) => {
                if (tab.openerTabId !== undefined) found({ ...details(tab.id, tab.pendingUrl ?? tab.url ?? ''), sourceTabId: tab.openerTabId, sourceFrameId: 0, sourceProcessId: -1 });
              })),
              TransitionType: names('link', 'typed', 'auto_bookmark', 'auto_subframe', 'manual_subframe', 'generated', 'start_page', 'form_submit', 'reload', 'keyword', 'keyword_generated'),
              TransitionQualifier: names('client_redirect', 'server_redirect', 'forward_back', 'from_address_bar'),
            });
          }
          feature('windows', { needs: null, events: 'onBoundsChanged', more: {
            WindowType: names('normal', 'popup', 'panel', 'app', 'devtools'), WindowState: names('normal', 'minimized', 'maximized', 'fullscreen', 'locked-fullscreen'),
            CreateType: names('normal', 'popup', 'panel'),
          } });
          for (const button of ['action', 'browserAction'].filter((k) => root[k])) feature(button, { needs: null, events: 'onUserSettingsChanged', more: {
            setBadgeTextColor: both(() => {}), getBadgeTextColor: both(() => [255, 255, 255, 255]), getUserSettings: both(() => ({ isOnToolbar: true })),
          } });
          feature('storage', { more: { AccessLevel: names('TRUSTED_CONTEXTS', 'TRUSTED_AND_UNTRUSTED_CONTEXTS') } });
          if (root.storage) {
            add(root.storage, { managed: { get: both(() => ({})), getKeys: both(() => []), getBytesInUse: both(() => 0), set: both(() => { throw new Error('This is a read-only store.'); }), onChanged: event('storage.managed.onChanged') } });
            for (const area of ['local', 'sync', 'session'].map((k) => root.storage[k]).filter(Boolean)) add(area, { setAccessLevel: both(() => {}), onChanged: event('storage.area.onChanged') });
            add(root.storage.sync ?? {}, { QUOTA_BYTES: 102400, QUOTA_BYTES_PER_ITEM: 8192, MAX_ITEMS: 512, MAX_WRITE_OPERATIONS_PER_HOUR: 1800, MAX_WRITE_OPERATIONS_PER_MINUTE: 120 });
            add(root.storage.local ?? {}, { QUOTA_BYTES: 10485760 });
          }
          for (const menu of ['contextMenus', 'menus'].map((k) => root[k]).filter(Boolean)) {
            add(menu, { ContextType: names('all', 'page', 'frame', 'selection', 'link', 'editable', 'image', 'video', 'audio', 'launcher', 'browser_action', 'page_action', 'action'),
              ItemType: names('normal', 'checkbox', 'radio', 'separator') });
            // An unknown place for an item makes WebKit refuse the whole item.
            const known = new Set(['all', 'page', 'frame', 'selection', 'link', 'editable', 'image', 'video', 'audio', 'action', 'browser_action', 'page_action', 'tab']);
            for (const name of ['create', 'update']) {
              const real = menu[name].bind(menu);
              menu[name] = (...args) => {
                const n = name === 'create' ? 0 : 1, item = args[n];
                if (item?.contexts) {
                  const contexts = [item.contexts].flat().filter((c) => known.has(c));
                  if (!contexts.length) { if (typeof args.at(-1) === 'function') args.at(-1)(); return item.id; }
                  args[n] = { ...item, contexts };
                }
                return real(...args);
              };
            }
          }
          feature('offscreen', { more: { Reason: names('TESTING', 'AUDIO_PLAYBACK', 'IFRAME_SCRIPTING', 'DOM_SCRAPING', 'BLOBS', 'DOM_PARSER', 'USER_MEDIA', 'DISPLAY_MEDIA', 'WEB_RTC',
            'CLIPBOARD', 'LOCAL_STORAGE', 'WORKERS', 'BATTERY_STATUS', 'MATCH_MEDIA', 'GEOLOCATION') } });
          if (root.declarativeNetRequest) add(root.declarativeNetRequest, {
            RuleActionType: names('block', 'redirect', 'allow', 'upgradeScheme', 'modifyHeaders', 'allowAllRequests'), HeaderOperation: names('append', 'set', 'remove'),
            ResourceType: names(...kinds, 'webtransport', 'webbundle'), DomainType: names('firstParty', 'thirdParty'),
            RequestMethod: names('connect', 'delete', 'get', 'head', 'options', 'patch', 'post', 'put', 'other'), UnsupportedRegexReason: names('syntaxError', 'memoryLimitExceeded'),
            DYNAMIC_RULESET_ID: '_dynamic', SESSION_RULESET_ID: '_session', GUARANTEED_MINIMUM_STATIC_RULES: 30000, MAX_NUMBER_OF_REGEX_RULES: 1000,
            MAX_NUMBER_OF_DYNAMIC_RULES: 30000, MAX_NUMBER_OF_UNSAFE_DYNAMIC_RULES: 5000, MAX_NUMBER_OF_SESSION_RULES: 5000, MAX_NUMBER_OF_UNSAFE_SESSION_RULES: 5000,
            getAvailableStaticRuleCount: both(() => 300000), getDisabledRuleIds: both(() => []), updateStaticRules: both(() => {}), onRuleMatchedDebug: event('declarativeNetRequest.onRuleMatchedDebug'),
          });
          if (root.webRequest) {
            add(root.webRequest, { ResourceType: names(...kinds), OnBeforeRequestOptions: names('blocking', 'requestBody', 'extraHeaders'),
              OnBeforeSendHeadersOptions: names('requestHeaders', 'blocking', 'extraHeaders'), OnHeadersReceivedOptions: names('blocking', 'responseHeaders', 'extraHeaders'),
              OnAuthRequiredOptions: names('responseHeaders', 'blocking', 'asyncBlocking', 'extraHeaders'), handlerBehaviorChanged: both(() => {}),
              MAX_HANDLER_BEHAVIOR_CHANGED_CALLS_PER_10_MINUTES: 20, onActionIgnored: event('webRequest.onActionIgnored') });
          }
          add(root.scripting ?? {}, { ExecutionWorld: names('ISOLATED', 'MAIN'), StyleOrigin: names('AUTHOR', 'USER') });
          feature('i18n', { needs: null, methods: 'detectLanguage' });
          feature('extension', { needs: null, more: { ViewType: names('tab', 'popup'), setUpdateUrlData() {}, inIncognitoContext: false } });

          // Permissions that WebKit has never heard of are Tern's to give.
          if (root.permissions) {
            const real = root.permissions, known = new Set(['activeTab', 'alarms', 'clipboardWrite', 'contextMenus', 'cookies', 'declarativeNetRequest', 'declarativeNetRequestFeedback',
              'declarativeNetRequestWithHostAccess', 'menus', 'offscreen', 'scripting', 'storage', 'tabs', 'unlimitedStorage', 'webNavigation', 'webRequest']);
            const mine = Object.fromEntries(['contains', 'request', 'remove', 'getAll'].map((k) => [k, real[k].bind(real)]));
            const split = ({ permissions = [], origins = [] } = {}) => {
              const theirs = {}, web = permissions.filter((p) => known.has(p));
              if (web.length) theirs.permissions = web;
              if (origins.length) theirs.origins = origins;
              return [permissions.filter((p) => !known.has(p)), Object.keys(theirs).length ? theirs : null];
            };
            real.contains = both(async (p) => { const [ours, theirs] = split(p); return ours.every(may) && (!theirs || await mine.contains(theirs)); });
            // WebKit has to be asked first, while the click still counts.
            real.request = both(async (p) => {
              const [ours, theirs] = split(p);
              if (theirs && !(await mine.request(theirs))) return false;
              const missing = ours.filter((x) => !may(x));
              if (missing.length && !(await call('permissions.request', [missing]))) return false;
              missing.forEach((x) => granted.add(x));
              build();
              return true;
            });
            real.remove = both(async (p) => {
              const [ours, theirs] = split(p);
              if (ours.length) { await call('permissions.remove', [ours]); ours.forEach((x) => granted.delete(x)); }
              return theirs ? mine.remove(theirs) : true;
            });
            real.getAll = both(async () => {
              const all = await mine.getAll(), extra = [...about.permissions, ...granted];
              return { ...all, permissions: [...new Set([...(all.permissions ?? []).filter((p) => p !== 'nativeMessaging'), ...extra])] };
            });
          }

          // What only Tern has. Run again when a permission is added.
          const build = () => {
            feature('notifications', { methods: 'create update clear getAll getPermissionLevel', events: 'onClicked onClosed onButtonClicked onPermissionLevelChanged onShowSettings',
              more: { TemplateType: names('basic', 'image', 'list', 'progress'), PermissionLevel: names('granted', 'denied') } });
            feature('history', { methods: 'search getVisits addUrl deleteUrl deleteRange deleteAll', events: 'onVisited onVisitRemoved', more: { TransitionType: names('link', 'typed', 'reload') } });
            feature('bookmarks', { methods: 'getTree getSubTree getChildren get getRecent search create update move remove removeTree', events:
              'onCreated onRemoved onChanged onMoved onChildrenReordered onImportBegan onImportEnded', more: { MAX_WRITE_OPERATIONS_PER_HOUR: 1000000, FolderType: names('bookmarks-bar', 'other') } });
            const downloads = feature('downloads', { methods: 'search pause resume cancel open show showDefaultFolder erase removeFile acceptDanger getFileIcon setUiOptions setShelfEnabled',
              events: 'onCreated onChanged onErased onDeterminingFilename', more: {
                // A blob lives in the page that made it, so its bytes go along.
                download: both(async (o) => {
                  if (!o?.url?.startsWith('blob:')) return call('downloads.download', [o]);
                  const bytes = new Uint8Array(await (await fetch(o.url)).arrayBuffer());
                  let text = '';
                  for (let n = 0; n < bytes.length; n += 32768) text += String.fromCharCode(...bytes.subarray(n, n + 32768));
                  return call('downloads.download', [{ ...o, url: 'data:application/octet-stream;base64,' + btoa(text) }]);
                }),
                State: names('in_progress', 'interrupted', 'complete'), FilenameConflictAction: names('uniquify', 'overwrite', 'prompt'), InterruptReason: names('USER_CANCELED', 'NETWORK_FAILED'),
                DangerType: names('safe', 'file', 'url'),
              } });
            const panel = { getLayout: both(() => ({ side: 'right' })), Side: names('left', 'right') };
            const forTab = (name) => both(async (o = {}) => call(name, [typeof o.tabId === 'number' ? { ...o, tabPlace: await placed(o.tabId) } : o]));
            feature('sidePanel', { methods: 'setPanelBehavior getPanelBehavior open close', events: 'onOpened onClosed',
              more: { ...panel, setOptions: forTab('sidePanel.setOptions'), getOptions: forTab('sidePanel.getOptions') } });
            if (about.keyword) feature('omnibox', { needs: null, methods: 'setDefaultSuggestion', events: 'onInputStarted onInputChanged onInputEntered onInputCancelled onDeleteSuggestion',
              more: { DescriptionStyleType: names('url', 'match', 'dim'), OnInputEnteredDisposition: names('currentTab', 'newForegroundTab', 'newBackgroundTab') } });
            feature('identity', { methods: 'launchWebAuthFlow getAuthToken', events: 'onSignInChanged', more: {
              getRedirectURL: (path = '') => `https://${runtime.id}.chromiumapp.org/${path.replace(/^\//, '')}`, getProfileUserInfo: both(() => ({ email: '', id: '' })), getAccounts: both(() => []),
              removeCachedAuthToken: both(() => {}), clearAllCachedAuthTokens: both(() => {}), AccountStatus: names('SYNC', 'ANY') } });
            feature('topSites', { methods: 'get' });
            feature('sessions', { methods: 'getRecentlyClosed restore', events: 'onChanged', more: { getDevices: both(() => []), MAX_SESSION_RESULTS: 25 } });
            feature('idle', { methods: 'queryState', events: 'onStateChanged', more: { IdleState: names('active', 'idle', 'locked'), setDetectionInterval(s) { call('idle.setDetectionInterval', [s]); }, getAutoLockDelay: both(() => 0) } });
            feature('search', { methods: 'query', more: { Disposition: names('CURRENT_TAB', 'NEW_TAB', 'NEW_WINDOW') } });
            feature('tts', { methods: 'stop pause resume isSpeaking getVoices', events: 'onEvent onVoicesChanged', more: { speak: both(async (text, o = {}) => {
              await call('tts.speak', [text, o]);
              o.onEvent?.({ type: 'start', charIndex: 0 });
              if (o.onEvent) call('tts.finished', []).then(() => o.onEvent({ type: 'end', charIndex: text.length }));
            }) } });
            feature('power', { more: { Level: names('system', 'display'), requestKeepAwake(level) { call('power.requestKeepAwake', [level]); }, releaseKeepAwake() { call('power.releaseKeepAwake', []); }, reportActivity: both(() => {}) } });
            feature('browsingData', { methods: 'remove removeAppcache removeCache removeCacheStorage removeCookies removeDownloads removeFileSystems removeFormData removeHistory ' +
              'removeIndexedDB removeLocalStorage removePasswords removeServiceWorkers removeWebSQL settings' });
            feature('management', { needs: null, methods: 'getSelf uninstallSelf', more: { ExtensionType: names('extension', 'theme'), ExtensionInstallType: names('admin', 'development', 'normal', 'sideload', 'other') } });
            feature('management', { methods: 'getAll get getPermissionWarningsById', events: 'onInstalled onUninstalled onEnabled onDisabled' });
            feature('tabGroups', { methods: 'get query update move', events: 'onCreated onUpdated onRemoved onMoved', more: { TAB_GROUP_ID_NONE: -1, Color: names('grey', 'blue', 'red', 'yellow', 'green', 'pink', 'purple', 'cyan', 'orange') } });
            feature('readingList', { methods: 'addEntry query removeEntry updateEntry', events: 'onEntryAdded onEntryRemoved onEntryUpdated' });
            feature('fontSettings', { methods: 'getFontList', events: 'onFontChanged', more: { ...settings({ font: '' }), getDefaultFontSize: both(() => ({ pixelSize: 16 })), getMinimumFontSize: both(() => ({ pixelSize: 0 })),
              getFont: both(() => ({ fontId: '' })), setFont: both(() => {}) } });
            for (const part of ['cpu', 'memory', 'display', 'storage']) feature('system.' + part, { methods: 'getInfo', events: 'onDisplayChanged onAttached onDetached' });
            feature('privacy', { more: {
              services: { ...settings({ alternateErrorPagesEnabled: false, autofillAddressEnabled: false, autofillCreditCardEnabled: false, safeBrowsingEnabled: true, searchSuggestEnabled: true, spellingServiceEnabled: false, translationServiceEnabled: true }),
                // Password managers turn off the browser's own.
                ...Object.fromEntries(['passwordSavingEnabled', 'autofillEnabled'].map((k) => [k, { onChange: event(`privacy.${k}`),
                  get: both((d) => call('privacy.passwords', ['get'])), set: both((d) => call('privacy.passwords', ['set', d.value])), clear: both(() => call('privacy.passwords', ['clear'])) }])) },
              network: settings({ networkPredictionEnabled: true, webRTCIPHandlingPolicy: 'default' }),
              websites: settings({ thirdPartyCookiesAllowed: false, hyperlinkAuditingEnabled: true, referrersEnabled: true, doNotTrackEnabled: false, protectedContentEnabled: true, topicsEnabled: false, fledgeEnabled: false, adMeasurementEnabled: false, relatedWebsiteSetsEnabled: false }),
              IPHandlingPolicy: names('default', 'default_public_and_private_interfaces', 'default_public_interface_only', 'disable_non_proxied_udp'),
            } });
            feature('proxy', { events: 'onProxyError', more: { Mode: names('direct', 'auto_detect', 'pac_script', 'fixed_servers', 'system'), Scheme: names('http', 'https', 'quic', 'socks4', 'socks5'),
              settings: { get: both(() => call('proxy.get', [])), set: both((d) => call('proxy.set', [d.value])), clear: both(() => call('proxy.clear', [])), onChange: event('proxy.settings.onChange') } } });
            const site = { get: both(() => ({ setting: 'allow' })), set: both(() => {}), clear: both(() => {}), getResourceIdentifiers: both(() => []) };
            feature('contentSettings', { more: Object.fromEntries(['cookies', 'images', 'javascript', 'location', 'popups', 'notifications', 'microphone', 'camera', 'automaticDownloads', 'plugins', 'sound', 'clipboard'].map((k) => [k, site])) });
            const Rule = class { constructor(o) { Object.assign(this, o); } };
            feature('declarativeContent', { events: 'onPageChanged', more: { PageStateMatcher: Rule, ShowAction: Rule, ShowPageAction: Rule, SetIcon: Rule, RequestContentScript: Rule } });
            feature('gcm', { methods: 'register unregister send', events: 'onMessage onMessagesDeleted onSendError', more: { MAX_MESSAGE_SIZE: 4096 } });
            feature('instanceID', { needs: 'gcm', methods: 'getID getCreationTime getToken deleteToken deleteID', events: 'onTokenRefresh' });
            // These steer or record other pages from the inside, for which WebKit has no door.
            feature('debugger', { methods: 'attach detach sendCommand', events: 'onEvent onDetach', more: { getTargets: both(() => []), DetachReason: names('target_closed', 'canceled_by_user') } });
            feature('tabCapture', { methods: 'capture getMediaStreamId', events: 'onStatusChanged', more: { getCapturedTabs: both(() => []) } });
            feature('desktopCapture', { more: { DesktopCaptureSourceType: names('screen', 'window', 'tab', 'audio'), chooseDesktopMedia(_, tab, done) { (done ?? tab)?.(''); return 0; }, cancelChooseDesktopMedia() {} } });
            feature('pageCapture', { methods: 'saveAsMHTML' });
            feature('dns', { methods: 'resolve' });
            feature('sidebarAction', { needs: null, methods: 'open close toggle isOpen', more: { setPanel: forTab('sidebarAction.setPanel'), getPanel: both(async (o) => (await call('sidebarAction.getPanel', [o]))?.path), setTitle: both(() => {}), setIcon: both(() => {}), getTitle: both(() => '') } });
            feature('contextualIdentities', { more: { query: both(() => []), get: both(() => null) }, events: 'onCreated onRemoved onUpdated' });
            feature('theme', { methods: '', events: 'onUpdated', more: { getCurrent: both(() => ({})), update: both(() => {}), reset: both(() => {}) } });
            scripts();
          };

          // Scripts that people bring themselves become files of the extension, which WebKit can then run like its own.
          const scripts = () => {
            if (!may('userScripts') || root.userScripts?.register || !root.scripting?.registerContentScripts) return;
            const known = 'tern-script-', world = (w) => w === 'MAIN' ? 'MAIN' : 'ISOLATED';
            const ready = async (s) => ({
              id: known + s.id, js: await call('userScripts.write', [s.id, s.js]), matches: s.matches?.length ? s.matches : ['<all_urls>'], ...(s.excludeMatches?.length ? { excludeMatches: s.excludeMatches } : {}),
              allFrames: !!s.allFrames, runAt: s.runAt ?? 'document_idle', world: world(s.world), persistAcrossSessions: true,
            });
            const all = () => call('userScripts.saved', []), save = (list) => call('userScripts.save', [list]);
            const drop = async (ids) => {
              const have = new Set((await root.scripting.getRegisteredContentScripts()).map((s) => s.id)), gone = ids.map((id) => known + id).filter((id) => have.has(id));
              if (gone.length) await root.scripting.unregisterContentScripts({ ids: gone });
            };
            const put = async (list) => { await drop(list.map((s) => s.id)); if (list.length) await root.scripting.registerContentScripts(await Promise.all(list.map(ready))); };
            root.userScripts = {
              ExecutionWorld: names('MAIN', 'USER_SCRIPT'),
              getScripts: both(async (f) => (await all()).filter((s) => !f?.ids || f.ids.includes(s.id))),
              register: both(async (list) => {
                const old = await all(), twice = list.find((s) => old.some((o) => o.id === s.id));
                if (twice) throw new Error(`Duplicate script ID '${twice.id}'`);
                await put(list);
                await save([...old, ...plain(list)]);
              }),
              update: both(async (list) => {
                const next = (await all()).map((s) => ({ ...s, ...plain(list.find((n) => n.id === s.id) ?? {}) }));
                await put(next.filter((s) => list.some((n) => n.id === s.id)));
                await save(next);
              }),
              unregister: both(async (f) => {
                const old = await all(), gone = old.filter((s) => !f?.ids || f.ids.includes(s.id)).map((s) => s.id);
                await drop(gone);
                await save(old.filter((s) => !gone.includes(s.id)));
              }),
              configureWorld: both(() => {}), getWorldConfigurations: both(() => []), resetWorldConfiguration: both(() => {}),
              execute: both(async (o) => root.scripting.executeScript({ target: o.target, world: world(o.world), files: await call('userScripts.write', ['now', o.js]) })),
            };
            add(runtime, { onUserScriptMessage: runtime.onMessage, onUserScriptConnect: runtime.onConnect });
          };
          build();
          if (about.optional.length) native('tern', { granted: true }).then((all) => { if (all?.length) { all.forEach((p) => granted.add(p)); build(); } }).catch(() => {});
          if (isBackground) collect();
          setTimeout(() => early.clear(), 5000);
        })
        """#
}
