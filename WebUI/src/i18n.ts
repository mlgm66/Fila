import { en, type Words } from './locales/en';
import ar from './locales/ar';
import de from './locales/de';
import es from './locales/es';
import fr from './locales/fr';
import it from './locales/it';
import ja from './locales/ja';
import ko from './locales/ko';
import ptBR from './locales/pt-BR';
import ru from './locales/ru';
import vi from './locales/vi';
import zhHans from './locales/zh-Hans';
import zhHant from './locales/zh-Hant';

const dictionaries = { ar, de, en, es, fr, it, ja, ko, 'pt-BR': ptBR, ru, vi, 'zh-Hans': zhHans, 'zh-Hant': zhHant };

type Language = keyof typeof dictionaries;

function preferredLanguage(): Language {
  for (const tag of [...navigator.languages, navigator.language]) {
    try {
      const locale = new Intl.Locale(tag);
      if (locale.language === 'zh') return locale.maximize().script === 'Hant' ? 'zh-Hant' : 'zh-Hans';
      if (locale.language === 'pt') return 'pt-BR';
      if (Object.prototype.hasOwnProperty.call(dictionaries, locale.language)) return locale.language as Language;
    } catch {
      continue;
    }
  }
  return 'en';
}

export const lang = preferredLanguage();
const words: Words = dictionaries[lang];

type Args<K extends keyof Words> = Words[K] extends (...a: infer A) => string ? A : [];

export function t<K extends keyof Words>(key: K, ...args: Args<K>): string {
  const value = words[key];
  return typeof value === 'function' ? (value as (...a: unknown[]) => string)(...args) : value;
}

export function bytes(n: number): string {
  if (n < 1024) return `${n} B`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let i = -1;
  do {
    n /= 1024;
    i++;
  } while (n >= 1024 && i < units.length - 1);
  return `${new Intl.NumberFormat(lang, { maximumFractionDigits: 1 }).format(n)} ${units[i]}`;
}

export function date(value: string): string {
  const d = new Date(value);
  return Number.isNaN(d.getTime())
    ? '—'
    : new Intl.DateTimeFormat(lang, { dateStyle: 'medium', timeStyle: 'short' }).format(d);
}
