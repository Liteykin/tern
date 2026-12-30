import { word } from './word.js';
chrome.storage.local.set({ word, history: typeof chrome.history?.search, notifications: typeof chrome.notifications });
