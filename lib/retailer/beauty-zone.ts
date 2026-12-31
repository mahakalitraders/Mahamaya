export interface BeautyTaxonomyNode {
  id: string;
  name: string;
  parent_id: string | null;
  image_url?: string | null;
}

const BEAUTY_ASCII_KEYWORDS =
  /\b(beauty|cosmetic|cosmetics|makeup|make-up|skin|skincare|face|lip|kajal|nail|serum|cream|lotion|cleanser|toner|sunscreen|personal\s*care|hair|shampoo|conditioner|hair\s*oil|soap|body\s*wash|fragrance|perfume|deodorant|grooming|hygiene)\b/i;

const BEAUTY_HINDI_KEYWORDS =
  /(?:ब्यूटी|सौंदर्य|कॉस्मेटिक|मेकअप|स्किन|त्वचा|केश|बाल|शैम्पू|साबुन|इत्र|पर्सनल\s*केयर)/;

/**
 * Beauty-zone membership is purely merchandising: a category matches when its
 * EN/HI name carries a beauty or personal-care term. (Category compliance
 * classification was retired by migration 0134 — there is no scope column to
 * consult, and a food-sounding name is simply not a beauty name.)
 */
export function isBeautyCategory(cat: BeautyTaxonomyNode): boolean {
  return BEAUTY_ASCII_KEYWORDS.test(cat.name) || BEAUTY_HINDI_KEYWORDS.test(cat.name);
}

/**
 * Resolves the set of active category IDs belonging to Beauty, Cosmetics,
 * Makeup, Skincare, and Personal Care using real DB taxonomy:
 *   1. Any category whose name matches beauty/personal-care terms (EN or HI).
 *   2. All active descendant subcategories of matched parent categories.
 */
export function resolveBeautyCategoryIds(categories: readonly BeautyTaxonomyNode[]): Set<string> {
  const byId = new Map(categories.map((c) => [c.id, c]));
  const matched = new Set<string>();

  for (const cat of categories) {
    if (isBeautyCategory(cat)) {
      matched.add(cat.id);
    }
  }

  // Propagate parent beauty categories down to all nested child categories.
  let changed = true;
  while (changed) {
    changed = false;
    for (const cat of categories) {
      if (matched.has(cat.id)) continue;
      if (cat.parent_id && matched.has(cat.parent_id) && byId.has(cat.parent_id)) {
        matched.add(cat.id);
        changed = true;
      }
    }
  }

  return matched;
}

export function currentEpochMs(): number {
  return Date.now();
}
