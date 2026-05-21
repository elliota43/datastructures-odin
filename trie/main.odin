package main

import "core:fmt"
import "core:mem"
import "core:strings"

Node :: struct {
	children: [26]^Node, // one slot per letter: nil means "no edge for this letter"
	is_word:  bool, // does the path to here spell a complete word?
}

Trie :: struct {
	root:      ^Node,
	allocator: mem.Allocator,
}

// Create a trie. The default `context.allocator` lets the caller just write
// `trie_make()`, with the option to pass in a custom allocator.
trie_make :: proc(allocator := context.allocator) -> Trie {
	t := Trie {
		allocator = allocator,
	}
	t.root, _ = new(Node, allocator)
	return t
}

// Tear down the whole trie.
trie_destroy :: proc(t: ^Trie) {
	node_destroy(t.root, t.allocator)
	t.root = nil
}

// Post-order recursive free: children first, so we are never dereferencing
// previously freed memory.
node_destroy :: proc(node: ^Node, allocator: mem.Allocator) {
	if node == nil {
		return
	}
	for child in node.children {
		node_destroy(child, allocator)
	}
	free(node, allocator)
}

// Insert a word. Walk character by character, creating child nodes for any
// characters that lack an edge and reusing the ones that exist. The reuse is
// what makes shared prefixes share storage.
trie_insert :: proc(t: ^Trie, word: string) {
	node := t.root

	for i in 0 ..< len(word) {
		idx := int(word[i] - 'a') // raw byte: index 0..25 for 'a'..'z'

		// "Edge missing" works because zero-init gives us nil pointer.
		if node.children[idx] == nil {
			child, _ := new(Node, t.allocator)
			node.children[idx] = child
		}
		node = node.children[idx] // descend
	}
	node.is_word = true // mark the end of the path
}

// Exact membership test. Walk the word; a missing edge means it's absent.
// If we consume the whole word, the answer is the terminal flag -- not merely
// that the path exists, since walking to a prefix like "ca" also succeeds.
trie_search :: proc(t: ^Trie, word: string) -> bool {
	node := t.root
	for i in 0 ..< len(word) {
		idx := int(word[i] - 'a')
		if node.children[idx] == nil {
			return false
		}
		node = node.children[idx]
	}
	return node.is_word
}

// Does any stored word start with `prefix`? Same walk as search, but
// the existence of the path is itself the answer
trie_starts_with :: proc(t: ^Trie, prefix: string) -> bool {
	node := t.root
	for i in 0 ..< len(prefix) {
		idx := int(prefix[i] - 'a')
		if node.children[idx] == nil {
			return false
		}
		node = node.children[idx]
	}
	return true
}

// Collect every stored word beginning with `prefix`. The returned slice and
// its strings are owned by the caller and must be freed (see main's defer).
// We walk to the prefix node, then DFS the subtree gathering terminal nodes.
trie_collect :: proc(t: ^Trie, prefix: string, allocator := context.allocator) -> []string {
	node := t.root

	for i in 0 ..< len(prefix) {
		idx := int(prefix[i] - 'a')
		if node.children[idx] == nil {
			return nil
		}

		node = node.children[idx]
	}

	results := make([dynamic]string, allocator)

	// A builder is a growing byte buffer. We reuse one buffer for the whole traversal,
	// appending a letter as we descend and truncating as we unwind,
	// instead of allocating a fresh string at every step
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	strings.write_string(&builder, prefix)

	gather(node, &builder, &results, allocator)
	return results[:]
}

// Recursive DFS helper. `builder` holds the spelling of the path from the
// root to `node`. If `node` is a word, snapshot the current path, then recurse into
// each existing child, pushing that child's letter and popping it after.
gather :: proc(
	node: ^Node,
	builder: ^strings.Builder,
	results: ^[dynamic]string,
	allocator: mem.Allocator,
) {
	if node.is_word {
		// clone, because the builder's bytes keep changing as we recurse
		append(results, strings.clone(strings.to_string(builder^), allocator))
	}

	for child, i in node.children {
		if child == nil {
			continue
		}

		letter := byte('a' + i)
		strings.write_byte(builder, letter) // push
		gather(child, builder, results, allocator)
		strings.pop_byte(builder) // pop
	}
}

main :: proc() {
	t := trie_make()

	defer trie_destroy(&t)

	for w in ([]string{"cat", "car", "card", "dog", "do"}) {
		trie_insert(&t, w)
	}

	fmt.println("search 'car' :", trie_search(&t, "car"))
	fmt.println("search 'ca'  :", trie_search(&t, "ca"))
	fmt.println("search 'do'  :", trie_search(&t, "do"))
	fmt.println("search 'cab' :", trie_search(&t, "cab"))

	// prefix existence
	fmt.println("startsWith 'ca':", trie_starts_with(&t, "ca"))
	fmt.println("startsWith 'z' :", trie_starts_with(&t, "z"))

	// autocomplete: every word under the 'ca' subtree
	completions := trie_collect(&t, "ca")

	defer {
		for c in completions {
			delete(c, t.allocator)
		}
		delete(completions)
	}

	fmt.println("completions of 'ca':", completions)
}
