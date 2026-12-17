package catalog

import (
	"sort"
	"strconv"
	"strings"
	"unicode"
)

// The phone page's search: the same rules as the Mac app's (Search.swift),
// so a query finds the same folders on both. Words in the folder's own name
// count most, then its parent's, then the folders above and the drive name.
// Prefixes and parts of words match, and small typos are forgiven.

var monthShort = []string{"jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"}
var monthLong = []string{"january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"}

// searchWords splits "ClientX_FinalCut-v3_240312" into client, x, final, cut, v, 3, 240312.
func searchWords(s string) []string {
	var out []string
	var cur []rune
	var prev rune
	flush := func() {
		if len(cur) > 0 {
			out = append(out, strings.ToLower(string(cur)))
			cur = cur[:0]
		}
	}
	for _, ch := range s {
		if !unicode.IsLetter(ch) && !unicode.IsDigit(ch) {
			flush()
			prev = 0
			continue
		}
		if prev != 0 {
			split := (unicode.IsLower(prev) && unicode.IsUpper(ch)) ||
				(unicode.IsLetter(prev) && unicode.IsDigit(ch)) ||
				(unicode.IsDigit(prev) && unicode.IsLetter(ch))
			if split {
				flush()
			}
		}
		cur = append(cur, ch)
		prev = ch
	}
	flush()
	return out
}

// indexWords adds month and year words for dates in a name: 240312 also
// matches mar, march and 2024.
func indexWords(s string) []string {
	t := searchWords(s)
	return append(t, dateWords(t)...)
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func dateWords(tokens []string) []string {
	var extra []string
	addMonth := func(m, year int) {
		if m < 1 || m > 12 {
			return
		}
		extra = append(extra, monthShort[m-1], monthLong[m-1])
		if year > 0 {
			extra = append(extra, strconv.Itoa(year))
		}
	}
	for i, t := range tokens {
		if !allDigits(t) {
			continue
		}
		switch {
		case len(t) == 8:
			y, _ := strconv.Atoi(t[:4])
			m, _ := strconv.Atoi(t[4:6])
			d, _ := strconv.Atoi(t[6:])
			if y >= 1990 && y <= 2100 && d >= 1 && d <= 31 {
				addMonth(m, y)
			}
		case len(t) == 6:
			yy, _ := strconv.Atoi(t[:2])
			m, _ := strconv.Atoi(t[2:4])
			d, _ := strconv.Atoi(t[4:])
			if m >= 1 && m <= 12 && d >= 1 && d <= 31 {
				addMonth(m, 2000+yy)
			}
		case len(t) == 4 && i+1 < len(tokens) && len(tokens[i+1]) == 2:
			y, _ := strconv.Atoi(t)
			if m, err := strconv.Atoi(tokens[i+1]); err == nil && y >= 1990 && y <= 2100 {
				addMonth(m, 0)
			}
		}
	}
	return extra
}

type searchEntry struct {
	drive  string
	folder int // index into that drive's folder list
	depth  int
}

type posting struct {
	entry int32
	tier  uint8 // 3 = folder name, 2 = parent folder, 1 = above, or the drive name
}

type searchIndex struct {
	entries  []searchEntry
	postings map[string][]posting
	vocab    []string
}

// buildSearchIndex indexes every folder of the given drives.
func buildSearchIndex(drives []*phoneDrive, folders map[string]*driveFolders) *searchIndex {
	ix := &searchIndex{postings: map[string][]posting{}}
	for _, d := range drives {
		df := folders[d.ID]
		if df == nil {
			continue
		}
		driveTokens := searchWords(d.Name)
		for fi, f := range df.list {
			idx := int32(len(ix.entries))
			parts := strings.Split(f.Path, "/")
			ix.entries = append(ix.entries, searchEntry{drive: d.ID, folder: fi, depth: len(parts) - 1})
			seen := map[string]uint8{}
			add := func(toks []string, tier uint8) {
				for _, t := range toks {
					if seen[t] < tier {
						seen[t] = tier
					}
				}
			}
			add(indexWords(parts[len(parts)-1]), 3)
			if len(parts) >= 2 {
				add(indexWords(parts[len(parts)-2]), 2)
			}
			for _, p := range parts[:max(0, len(parts)-2)] {
				add(indexWords(p), 1)
			}
			add(driveTokens, 1)
			for t, tier := range seen {
				ix.postings[t] = append(ix.postings[t], posting{entry: idx, tier: tier})
			}
		}
	}
	ix.vocab = make([]string, 0, len(ix.postings))
	for t := range ix.postings {
		ix.vocab = append(ix.vocab, t)
	}
	return ix
}

type tokenMatch struct {
	token string
	score float64
}

func (ix *searchIndex) matches(word string) []tokenMatch {
	var out []tokenMatch
	exact := false
	for _, t := range ix.vocab {
		switch {
		case t == word:
			out = append(out, tokenMatch{t, 1})
			exact = true
		case strings.HasPrefix(t, word):
			out = append(out, tokenMatch{t, 0.9})
		case len(word) >= 3 && strings.Contains(t, word):
			out = append(out, tokenMatch{t, 0.7})
		}
	}
	// Typos: one edit for 4+ letters, two for 7+.
	n := len([]rune(word))
	if n >= 4 && !exact {
		maxD := 1
		if n >= 7 {
			maxD = 2
		}
		for _, t := range ix.vocab {
			tn := len([]rune(t))
			if tn-n > maxD || n-tn > maxD || strings.HasPrefix(t, word) {
				continue
			}
			if d := editDistance(word, t, maxD); d <= maxD {
				s := 0.5
				if d == 1 {
					s = 0.6
				}
				out = append(out, tokenMatch{t, s})
			}
		}
	}
	return out
}

// editDistance is Levenshtein distance, giving up early past limit.
func editDistance(a, b string, limit int) int {
	ar, br := []rune(a), []rune(b)
	prev := make([]int, len(br)+1)
	cur := make([]int, len(br)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ar); i++ {
		cur[0] = i
		best := cur[0]
		for j := 1; j <= len(br); j++ {
			cost := 1
			if ar[i-1] == br[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
			best = min(best, cur[j])
		}
		if best > limit {
			return limit + 1
		}
		prev, cur = cur, prev
	}
	return prev[len(br)]
}

type searchHit struct {
	entry int32
	score float64
	size  int64
}

// search returns the best matches first, and how many matched in all.
func (ix *searchIndex) search(query string, drives map[string]*phoneDrive, folders map[string]*driveFolders, nowTs int64, limit int) ([]searchHit, int) {
	words := searchWords(query)
	if len(words) == 0 {
		return nil, 0
	}
	var scores map[int32]float64
	for wi, w := range words {
		best := map[int32]float64{}
		for _, m := range ix.matches(w) {
			for _, p := range ix.postings[m.token] {
				if s := m.score * float64(p.tier); best[p.entry] < s {
					best[p.entry] = s
				}
			}
		}
		next := map[int32]float64{}
		for e, s := range best {
			if wi > 0 {
				prev, ok := scores[e]
				if !ok {
					continue
				}
				s += prev
			}
			next[e] = s
		}
		scores = next
		if len(scores) == 0 {
			return nil, 0
		}
	}
	hits := make([]searchHit, 0, len(scores))
	for i, s := range scores {
		e := ix.entries[i]
		score := s - float64(e.depth)*0.02
		if d := drives[e.drive]; d != nil {
			if d.State == "plugged" {
				score += 0.3
			} else if nowTs-d.LastSeenAt < 7*86400 {
				score += 0.15
			}
		}
		hits = append(hits, searchHit{entry: i, score: score, size: folders[e.drive].list[e.folder].Size})
	}
	sort.Slice(hits, func(a, b int) bool {
		if hits[a].score != hits[b].score {
			return hits[a].score > hits[b].score
		}
		return hits[a].size > hits[b].size
	})
	total := len(hits)
	if len(hits) > limit {
		hits = hits[:limit]
	}
	return hits, total
}
