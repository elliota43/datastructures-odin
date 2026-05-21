package main

// A radix tree (compressed trie / Patricia tree) specialized to ASCII strings.
//
// The defining difference from a plain tree: edges carry strings, not single characters.
// A node exists only if it is a branching point or a word-end,
// so every unbranching chain of single-child nodes a plain trie would create is
// collapsed into one edge whose label is the whole substring.
//
// The interesting work is in `radix_insert`; when an incoming word agrees
// with an edge label only partway, the edge must be SPLIT at the divergence point,
// creating a new branch node. That split is the heart of the structure.


import "core:fmt"
import "core:mem"
import "core:strings"

// An edge from a node to a child, labeled with the substring it spells.
Edge :: struct {
	label: string,
	child: ^Node,
}

Node :: struct {
	edges:   [dynamic]Edge, // at most one edge per distinct first byte
	is_word: bool, // did a word end at this node ?
}

Radix :: struct {
	root:      ^Node,
	allocator: mem.Allocator,
}

radix_make :: proc(allocator := context.allocator) -> Radix {
	r := Radix {
		allocator = allocator,
	}
	r.root, _ = new(Node, allocator)
	return r
}

radix_destroy :: proc(r: ^Radix) {
	node_destroy(r.root, r.allocator)
	r.root = nil
}

node_destroy :: proc(node: ^Node, allocator: mem.Allocator) {
	if node == nil {
		return
	}

	for e in node.edges {
		node_destroy(e.child, allocator)
		delete(e.label, allocator)
	}

	delete(node.edges)
	free(node, allocator)
}

// Longest common prefix length: how many leading bytes do `a` and `b` share?
// This single measurement drives every split - it locates exactly where an
// edge label and an incoming word agree, and therefore where they diverge.
common_prefix_len :: proc(a, b: string) -> int {
	n := min(len(a), len(b))
	i := 0
	for i < n && a[i] == b[i] {
		i += 1
	}
	return i
}

radix_insert :: proc(r: ^Radix, word: string) {
	node := r.root
	rest := word // the suffix of `word` still needing placement

	for {
		// case: nothing left - the current node is the word's end. Reached
		// e.g. when inserting "roman" and an edge "roman" was already consumed
		if len(rest) == 0 {
			node.is_word = true
			return
		}

		// at most one edge can share a first byte with `rest`
		// radix invariant forbids two edges with the same leading byte
		edge_idx := -1
		for e, i in node.edges {
			if e.label[0] == rest[0] {
				edge_idx = i
				break
			}
		}

		// case: no matching edge -- attach the whole remainder as a new edge
		if edge_idx == -1 {
			leaf, _ := new(Node, r.allocator)
			leaf.is_word = true
			append(&node.edges, Edge{label = strings.clone(rest, r.allocator), child = leaf})
			return
		}

		edge := node.edges[edge_idx]
		cpl := common_prefix_len(rest, edge.label)

		if cpl == len(edge.label) {
			// case: edge label fully matched -- descend and continue with
			// the leftover of `rest`. (Insert "romanus" over an edge "roman"
			// consume "roman", loop again with rest = "us").
			node = edge.child
			rest = rest[cpl:]
			continue
		}

		// case: divergence partway through the edge label -- SPLIT at `cpl`
		//
		// Edge "romane" + insert "romanus": cpl = 5 ("roman"), create a branch
		// for "roman", re-hang the old child under leftover label "e", rewrite
		// the original edge to "roman" -> branch, then place our tail "us"
		branch, _ := new(Node, r.allocator)

		// Re-attach the original child under the branch via the OLD label's tail
		append(
			&branch.edges,
			Edge{label = strings.clone(edge.label[cpl:], r.allocator), child = edge.child},
		)

		// Rewrite the original edge: shared prefix 0-> branch
		// Free the old, longer label since we own it and are replacing it.
		old_label := node.edges[edge_idx].label
		node.edges[edge_idx].label = strings.clone(edge.label[:cpl], r.allocator)
		node.edges[edge_idx].child = branch
		delete(old_label, r.allocator)


		tail := rest[cpl:]
		if len(tail) == 0 {
			// case: our word IS exactly the shared prefix (insert "roman" when
			// "roman" existed) -- the branch node itself is the word end
			branch.is_word = true
		} else {
			// case: our word continues past the prefix - hang the tail as a sibling
			// of the re-attached old child
			leaf, _ := new(Node, r.allocator)
			leaf.is_word = true
			append(&branch.edges, Edge{label = strings.clone(tail, r.allocator), child = leaf})

		}
		return
	}
}

radix_search :: proc(r: ^Radix, word: string) -> bool {
	node := r.root
	rest := word

	for {
		// consumed the whole word: present iff this node is a word-end
		if len(rest) == 0 {
			return node.is_word
		}

		edge_idx := -1
		for e, i in node.edges {
			if e.label[0] == rest[0] {
				edge_idx = i
				break
			}
		}
		if edge_idx == -1 {
			return false
		}

		edge := node.edges[edge_idx]
		cpl := common_prefix_len(rest, edge.label)

		// The label must match in full. a partial match means the word
		// diverges
		if cpl != len(edge.label) {
			return false
		}

		node = edge.child
		rest = rest[cpl:]
	}
}

// Does any stored word start with `prefix`? Like search, but a partial match
// against the final edge is acceptable -- the prefix can end midway along
// an dedge label and still be a valid prefix of the word the edge leads to
radix_starts_with :: proc(r: ^Radix, prefix: string) -> bool {
	node := r.root
	rest := prefix

	for {
		if len(rest) == 0 {
			return true
		}

		edge_idx := -1
		for e, i in node.edges {
			if e.label[0] == rest[0] {
				edge_idx = i
				break
			}
		}

		if edge_idx == -1 {
			return false
		}

		edge := node.edges[edge_idx]
		cpl := common_prefix_len(rest, edge.label)

		// if `rest` is exhausted partway down this edge, the prefix is satisfied
		// - every word under this edge begins with for i in `prefix`
		if cpl == len(rest) {
			return true
		}

		// otherwise the edge must be fully consumed to keep descending
		if cpl != len(edge.label) {
			return false
		}

		node = edge.child
		rest = rest[cpl:]
	}
}


main :: proc() {
	r := radix_make()
	defer radix_destroy(&r)

	// "dog" inserts as a single edge (no branching)
	// "romane" then "romanus" forces the edge split at "roman"
	// "roman" then lands exactly on the branch
	for w in ([]string{"dog", "romane", "romanus", "roman"}) {
		radix_insert(&r, w)
	}

	fmt.println("search 'dog'      :", radix_search(&r, "dog"))
	fmt.println("search 'romane'   :", radix_search(&r, "romane"))
	fmt.println("search 'romanus'  :", radix_search(&r, "romanus"))
	fmt.println("search 'roman'    :", radix_search(&r, "roman"))
	fmt.println("search 'roma'     :", radix_search(&r, "roma")) // this will return false for the exact match search
	fmt.println("search 'do'       :", radix_search(&r, "do"))
	fmt.println("search 'romulus'  :", radix_search(&r, "romulus"))

	fmt.println("startsWith 'rom'  :", radix_starts_with(&r, "rom"))
	fmt.println("startsWith 'do'   :", radix_starts_with(&r, "do"))
	fmt.println("startsWith 'cat'  :", radix_starts_with(&r, "cat"))
}
