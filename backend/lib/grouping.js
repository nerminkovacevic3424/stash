// Pure helpers that keep folders tidy: spotting near-duplicate folder names,
// tidying new names, and checking the AI's tidy-up plan against the library
// it was given. No network here, so all of it is unit tested.

const SMALL_WORDS = new Set(['a', 'an', 'and', 'as', 'at', 'for', 'in', 'of', 'on', 'or', 'the', 'to', '&']);

// Different words people use for the same kind of folder. Each list maps to
// its first entry, so "Gym" and "Workouts" count as the same folder.
const SYNONYMS = [
  ['recipe', 'recipes', 'cooking', 'food', 'meals', 'meal'],
  ['workout', 'workouts', 'gym', 'fitness', 'exercise', 'exercises', 'training'],
  ['travel', 'travels', 'trips', 'trip', 'places to go', 'travel ideas'],
  ['home decor', 'decor', 'interior', 'interiors', 'interior design', 'home ideas'],
  ['funny', 'humor', 'humour', 'memes', 'comedy', 'lol'],
  ['music', 'songs'],
  ['diy', 'crafts', 'craft', 'diy projects'],
  ['fashion', 'outfits', 'outfit', 'style', 'clothes'],
  ['beauty', 'makeup', 'skincare'],
  ['tech', 'technology', 'gadgets'],
  ['money', 'finance', 'personal finance', 'investing'],
  ['books', 'reading', 'book recs'],
  ['movies', 'films', 'film', 'tv', 'shows', 'movies & tv'],
  ['restaurants', 'places to eat', 'food spots', 'eat out'],
  ['parenting', 'kids', 'baby'],
  ['pets', 'dogs', 'cats'],
  ['garden', 'gardening', 'plants'],
];
const CANON = new Map();
for (const group of SYNONYMS) for (const word of group) CANON.set(word, group[0]);

/** Removes emoji and punctuation, lowercases and singularises each word. */
export function normalizeFolderName(name) {
  if (typeof name !== 'string') return '';
  const plain = name
    .normalize('NFKC')
    .toLowerCase()
    .replace(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}]/gu, ' ')
    .replace(/\band\b/g, '&')
    .replace(/[^\p{L}\p{N}&]+/gu, ' ')
    .trim()
    .replace(/\s+/g, ' ');
  if (CANON.has(plain)) return CANON.get(plain);
  const singular = plain
    .split(' ')
    .map((w) => (w.length > 3 && w.endsWith('ies') ? w.slice(0, -3) + 'y' : w.length > 3 && /[^s]s$/.test(w) ? w.slice(0, -1) : w))
    .join(' ');
  return CANON.get(singular) ?? singular;
}

/** The existing folder that means the same as `name`, if any. */
export function findSameFolder(name, folders) {
  const key = normalizeFolderName(name);
  if (!key) return null;
  return folders.find((f) => normalizeFolderName(f.name) === key) ?? null;
}

/** "home DECOR ideas" → "Home Decor Ideas"; keeps short words and acronyms as written. */
export function titleCase(name) {
  return name
    .trim()
    .replace(/\s+/g, ' ')
    .split(' ')
    .map((w, i) => {
      if (i > 0 && SMALL_WORDS.has(w.toLowerCase())) return w.toLowerCase();
      if (w.length > 1 && w.length <= 4 && w === w.toUpperCase() && /\p{L}/u.test(w)) return w; // DIY, TV, ASMR
      return w.charAt(0).toUpperCase() + w.slice(1).toLowerCase();
    })
    .join(' ');
}

/** A usable new-folder name, or null. */
export function cleanFolderName(raw) {
  if (typeof raw !== 'string') return null;
  const name = titleCase(raw.replace(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}#]/gu, '')).slice(0, 30).trim();
  if (!name || normalizeFolderName(name) === 'unsorted') return null;
  return name;
}

// Names that say nothing about the subject: the AI is told not to use them,
// and the plan drops any that slip through.
const VAGUE_WORDS =
  'misc miscellaneous stuff other others random saved save favorites favourites favorite fav favs interesting cool inspiration ideas things general lifestyle content new folder untitled videos video reels reel shorts clips posts tiktok tiktoks instagram youtube pinterest';
let vague;
export function isVagueFolderName(name) {
  vague ??= new Set(VAGUE_WORDS.split(' ').map(normalizeFolderName));
  const words = normalizeFolderName(name).split(' ').filter((w) => w && w !== '&');
  return words.length > 0 && words.every((w) => vague.has(w) || /^\d+$/.test(w));
}

export const cleanEmoji = (raw) => [...(typeof raw === 'string' ? raw.trim() : '')].slice(0, 4).join('') || '📁';

/**
 * Checks the AI's tidy-up plan against the library it was shown: drops
 * unknown ids, conflicting changes and new folders that already exist (their
 * posts become plain moves instead).
 */
export function cleanTidyPlan(out, folders, unsorted) {
  const folderIds = new Set(folders.map((f) => f.id));
  const postIds = new Set(unsorted.map((p) => p.id));
  const used = new Set();
  const merges = [];
  for (const m of out?.merges ?? []) {
    if (m.from_id === m.into_id || !folderIds.has(m.from_id) || !folderIds.has(m.into_id)) continue;
    if (used.has(m.from_id) || used.has(m.into_id)) continue;
    used.add(m.from_id).add(m.into_id);
    merges.push({ fromId: m.from_id, intoId: m.into_id, reason: String(m.reason ?? '').trim().slice(0, 160) });
  }

  // A folder that is merged away cannot also be renamed, and a rename may not
  // collide with another folder.
  const renames = [];
  for (const r of out?.renames ?? []) {
    if (!folderIds.has(r.folder_id) || used.has(r.folder_id)) continue;
    const name = cleanFolderName(r.name);
    const current = folders.find((f) => f.id === r.folder_id);
    if (!name || isVagueFolderName(name) || !current || normalizeFolderName(name) === normalizeFolderName(current.name)) continue;
    const clash = findSameFolder(name, folders);
    if (clash && clash.id !== r.folder_id) continue;
    if (renames.some((x) => normalizeFolderName(x.name) === normalizeFolderName(name))) continue;
    used.add(r.folder_id);
    renames.push({ folderId: r.folder_id, name, emoji: cleanEmoji(r.emoji), reason: String(r.reason ?? '').trim().slice(0, 160) });
  }

  // Every Unsorted post goes to at most one place; the first suggestion wins.
  const placed = new Set();
  const merged = new Map(merges.map((m) => [m.fromId, m.intoId]));
  const moves = [];
  const move = (postId, folderId) => {
    if (!postIds.has(postId) || placed.has(postId) || !folderIds.has(folderId)) return;
    placed.add(postId);
    moves.push({ postId, folderId: merged.get(folderId) ?? folderId });
  };
  for (const m of out?.moves ?? []) move(m.post_id, m.folder_id);

  const groups = [];
  for (const g of out?.groups ?? []) {
    const name = cleanFolderName(g.name);
    if (!name || isVagueFolderName(name)) continue;
    const existing = findSameFolder(name, folders) ?? findSameFolder(name, renames.map((r) => ({ id: r.folderId, name: r.name })));
    const ids = [...new Set(g.post_ids ?? [])].filter((id) => postIds.has(id) && !placed.has(id));
    if (existing) {
      for (const id of ids) move(id, existing.id);
      continue;
    }
    const twin = groups.find((x) => normalizeFolderName(x.name) === normalizeFolderName(name));
    if (twin) {
      for (const id of ids) placed.add(id);
      twin.postIds.push(...ids);
      continue;
    }
    if (ids.length < 2) continue; // a folder for one post is not worth suggesting
    for (const id of ids) placed.add(id);
    groups.push({ name, emoji: cleanEmoji(g.emoji), postIds: ids, reason: String(g.reason ?? '').trim().slice(0, 160) });
  }
  return { merges, renames, moves, groups };
}
