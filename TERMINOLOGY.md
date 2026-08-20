# Tree Terminology

Standard terms used in this project for communicating about the tree UI.

## Structure

- **Root** — The invisible top-level node (`.`). Not rendered directly; its children appear as the top-level items.
- **Node** — Any item in the tree. There are three types:
  - **Directory node** — A collapsible node representing a filesystem directory. Displays a match count.
  - **File node** — A collapsible node representing a file. Displays an icon and match count.
  - **Match node** — A leaf node representing a single search match (line:col + text).
- **Leaf** — A node with no children. Match nodes are always leaves.
- **Branch** — A node that can have children (directory or file nodes). Also called a "parent."

## Relationships

- **Parent** — The node one level up that contains a given node.
- **Child / Children** — Nodes directly contained by a parent.
- **Sibling** — Nodes sharing the same parent, at the same depth level.
- **Depth / Level** — How many ancestors a node has. Root-level items are depth 0.
- **Root-level** — Nodes whose parent is the invisible root (depth 0). These are rendered by a separate code path in `render.lua`.

## Visual Elements

- **Branch character** — `├─` (mid-sibling) or `└─` (last sibling). The character connecting a node to its parent's vertical line.
- **Connector / Guide line** — The `│` vertical line running down from a parent, linking its children visually.
- **Indent** — The whitespace + connector characters that prefix each line, encoding the node's depth and parent chain.
- **Tree prefix** — The full sequence of indent + branch character before a node's content.

## Actions

- **Expand** — Open a branch node to reveal its children.
- **Collapse** — Close a branch node to hide its children.
- **Toggle** — Switch a branch between expanded and collapsed.

## Example

```
├─ src (5)                  ← directory node (depth 0, root-level, branch character ├─)
│ ├─  main.lua (3)         ← file node (depth 1, connector │ from parent)
│ │ ├─ 10:5: local foo     ← match node (depth 2, leaf)
│ │ └─ 25:1: function bar  ← match node (last sibling, └─)
│ └─  util.lua (2)         ← file node (last sibling of src, └─)
│   ├─ 3:1: require        ← match node
│   └─ 7:3: return M       ← match node (last sibling)
└─ README.md (1)            ← file node (depth 0, root-level, last sibling └─)
  └─ 1:1: # Title           ← match node (connector is spaces because parent is last)
```
