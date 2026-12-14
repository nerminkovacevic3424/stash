import test from 'node:test';
import assert from 'node:assert/strict';
import { cleanFolderName, cleanTidyPlan, findSameFolder, normalizeFolderName, titleCase } from '../lib/grouping.js';

test('treats plurals, emoji, case and synonyms as the same folder', () => {
  assert.equal(normalizeFolderName('🍝 Recipes'), normalizeFolderName('recipe'));
  assert.equal(normalizeFolderName('Gym'), normalizeFolderName('Workouts'));
  assert.equal(normalizeFolderName('Home & Decor'), normalizeFolderName('home and decor'));
  assert.equal(normalizeFolderName('Stories'), 'story');
  assert.notEqual(normalizeFolderName('Travel'), normalizeFolderName('Restaurants'));
  assert.notEqual(normalizeFolderName('Glass'), normalizeFolderName('Gla'));

  const folders = [{ id: 'a', name: 'Workouts' }, { id: 'b', name: 'Travel' }];
  assert.equal(findSameFolder('Fitness', folders)?.id, 'a');
  assert.equal(findSameFolder('Trips', folders)?.id, 'b');
  assert.equal(findSameFolder('Skincare', folders), null);
});

test('cleans new folder names', () => {
  assert.equal(titleCase('home DECOR ideas'), 'Home Decor Ideas');
  assert.equal(titleCase('DIY projects'), 'DIY Projects');
  assert.equal(titleCase('places to go'), 'Places to Go');
  assert.equal(cleanFolderName('  🧴 skincare #tips '), 'Skincare Tips');
  assert.equal(cleanFolderName('Unsorted'), null);
  assert.equal(cleanFolderName(''), null);
});

const folders = [
  { id: 'f1', name: 'Recipes' },
  { id: 'f2', name: 'Food' },
  { id: 'f3', name: 'Stuff' },
  { id: 'f4', name: 'Travel' },
];
const unsorted = ['p1', 'p2', 'p3', 'p4', 'p5'].map((id) => ({ id, text: id }));

test('keeps a sensible tidy plan as it is', () => {
  const plan = cleanTidyPlan(
    {
      merges: [{ from_id: 'f2', into_id: 'f1', reason: 'Same topic.' }],
      renames: [{ folder_id: 'f3', name: 'plants', emoji: '🪴', reason: 'All houseplants.' }],
      moves: [{ post_id: 'p1', folder_id: 'f4' }],
      groups: [{ name: 'Skincare', emoji: '🧴', post_ids: ['p2', 'p3', 'p5'], reason: 'Skincare posts.' }],
    },
    folders,
    unsorted,
  );
  assert.deepEqual(plan.merges, [{ fromId: 'f2', intoId: 'f1', reason: 'Same topic.' }]);
  assert.deepEqual(plan.renames, [{ folderId: 'f3', name: 'Plants', emoji: '🪴', reason: 'All houseplants.' }]);
  assert.deepEqual(plan.moves, [{ postId: 'p1', folderId: 'f4' }]);
  assert.deepEqual(plan.groups, [{ name: 'Skincare', emoji: '🧴', postIds: ['p2', 'p3', 'p5'], reason: 'Skincare posts.' }]);
});

test('drops conflicting and unknown changes', () => {
  const plan = cleanTidyPlan(
    {
      merges: [
        { from_id: 'f2', into_id: 'f1', reason: '' },
        { from_id: 'f1', into_id: 'f4', reason: 'f1 already used' },
        { from_id: 'nope', into_id: 'f4', reason: '' },
      ],
      renames: [
        { folder_id: 'f2', name: 'Meals', emoji: '', reason: 'merged away' },
        { folder_id: 'f3', name: 'Trips', emoji: '', reason: 'clashes with Travel' },
      ],
      moves: [
        { post_id: 'p1', folder_id: 'f2' }, // into a merged folder: goes to the one kept
        { post_id: 'p1', folder_id: 'f4' }, // same post twice
        { post_id: 'zzz', folder_id: 'f4' },
      ],
      groups: [
        { name: 'Solo', emoji: '', post_ids: ['p2'], reason: 'one post' },
        { name: 'Cooking', emoji: '', post_ids: ['p3', 'p4'], reason: 'already exists as Recipes' },
        { name: 'Skin care', emoji: '', post_ids: ['p1', 'p5', 'p5'], reason: 'p1 placed already' },
      ],
    },
    folders,
    unsorted,
  );
  assert.equal(plan.merges.length, 1);
  assert.deepEqual(plan.renames, []);
  assert.deepEqual(plan.moves, [
    { postId: 'p1', folderId: 'f1' },
    { postId: 'p3', folderId: 'f1' },
    { postId: 'p4', folderId: 'f1' },
  ]);
  assert.deepEqual(plan.groups, []); // "Solo" and "Skin care" are left with one post each
  assert.equal(plan.merges[0].reason, '');
});

test('survives an empty or missing answer', () => {
  assert.deepEqual(cleanTidyPlan(null, folders, unsorted), { merges: [], renames: [], moves: [], groups: [] });
});
