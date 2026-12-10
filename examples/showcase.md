# SuperMarkdown Showcase

Welcome to **super-markdown.nvim**! This document demonstrates all features of the plugin in action.

---

## 1. Checklists & Task Management

Interactive checkboxes that can be toggled using `<leader>mx`:

- [ ] Unchecked task (press `<leader>mx` to check)
- [x] Completed task with green checkmark
- [-] Canceled or postponed task
- [/] Task currently in progress
- [!] Urgent / high-priority item
- [?] Open question needing investigation

---

## 2. GitHub & Obsidian Callouts

> [!NOTE]
> This is an informative callout note. Notice the styled vertical bar and icon.

> [!TIP]
> You can preview any Mermaid diagram by placing your cursor inside the block and pressing `<leader>mp`.

> [!IMPORTANT]
> The TOC viewer seamlessly integrates with Telescope or Snacks to let you jump anywhere instantly.

> [!WARNING]
> In-buffer rendering makes reading documents a joy without needing an external browser!

> [!CAUTION]
> Always verify database migrations before running them in production environments.

> [!TODO]
> Implement automatic image paste directly from system clipboard.

---

## 3. Interactive Tables

Press `<leader>mtf` inside any table to auto-format and align columns. Press `<Tab>` and `<S-Tab>` to navigate cells!

| Feature                       |   SuperMarkdown    | render-markdown | markdown-preview |
| :---------------------------- | :----------------: | :-------------: | :--------------- |
| **In-buffer live rendering**  |       ✅ Yes       |     ✅ Yes      | ❌ Browser only  |
| **Mermaid diagram rendering** | ✅ Kitty/ASCII/Web |      ❌ No      | ⚠️ Browser only  |
| **Telescope TOC Search**      |       ✅ Yes       |      ❌ No      | ❌ No            |
| **Table formatting & <Tab>**  |    ✅ Built-in     |      ❌ No      | ❌ No            |
| **Smart list continuation**   |    ✅ Built-in     |      ❌ No      | ❌ No            |

---

## 4. Mermaid Diagram Architecture

Place your cursor on any diagram below and run `:SuperMarkdown mermaid` (or press `<leader>mp`). You can press `t` inside the floating window to instantly toggle between **Termaid** and **Internal** renderers!

### Parallel Processing Streams (Horizontal Sub-Diagrams)

```mermaid
flowchart LR
    subgraph Ingestion["Ingestion Pipeline"]
        direction LR
        Client["Web / Mobile App"] -->|HTTPS| CDN["Cloudflare CDN"]
        CDN -->|Route| WAF["API Gateway"]
    end

    subgraph Processing["Parallel Processing Streams"]
        direction LR
        subgraph StreamA["Real-Time Stream"]
            direction LR
            Kafka["Kafka Cluster"] -->|Consume| Flink["Flink Processor"]
            Flink -->|Write| Redis[("Redis Cache")]
        end

        subgraph StreamB["Batch Analytics"]
            direction LR
            Lake[("Data Lake")] -->|ETL| Spark["Spark Workers"]
            Spark -->|Index| ClickHouse[("ClickHouse")]
        end
    end

    subgraph Delivery["Delivery & Dashboards"]
        direction LR
        Redis -->|Read| API["GraphQL API"]
        ClickHouse -->|Metrics| Dash["Live Dashboard"]
    end

    WAF -->|Publish| Kafka
    WAF -->|Archive| Lake
    API -->|Response| Client
```

### Basic Decision Flowchart

```mermaid
graph TD
    A[Start Markdown Edit] --> B{Render Mode?}
    B -->|In-Buffer| C[Extmarks & Conceal]
    B -->|Mermaid| D[Kitty Graphics / ASCII]
    B -->|TOC| E[Telescope Live Search]
    C --> F[Seamless Experience]
    D --> F
    E --> F
```

### Sequence Flow Diagram

```mermaid
sequenceDiagram
autonumber
    actor User as User (Neovim)
    participant SM as super-markdown.nvim
    participant Term as Terminal / Kitty
    User->>SM: Press <leader>mp on block
    SM->>SM: Hash & Check Cache
    SM->>Term: Stream Kitty Graphics / icat
    Term-->>User: Render Diagram in Float Window
    Term-->>SM: testing
```

---

## 5. Code Blocks with Badges

### Lua Configuration Snippet

```lua
local super_markdown = require("super-markdown")

super_markdown.setup({
  render = {
    enabled = true,
  },
  mermaid = {
    theme = "dark",
  },
})
```

### Python Snippets

```python
from dataclasses import dataclass
from typing import List, Optional


@dataclass
class TaskMetric:
    name: str
    duration_ms: float
    completed: bool = True

    def throughput(self, batch_size: int = 100) -> float:
        """Calculates items processed per second."""
        if self.duration_ms <= 0:
            raise ValueError("duration_ms must be positive")
        return (batch_size / self.duration_ms) * 1000.0


def summarize_metrics(metrics: List[TaskMetric]) -> Optional[str]:
    active = [m for m in metrics if m.completed]
    if not active:
        return None
    avg_tp = sum(m.throughput() for m in active) / len(active)
    return f"Processed {len(active)} tasks (avg: {avg_tp:.2f} ops/sec)"
```

### Java Snippets

```java
package dev.supermarkdown.showcase;

import java.time.Duration;
import java.util.List;
import java.util.stream.Collectors;

public record RenderJob(String documentId, int lineCount, Duration elapsed) {

    public double linesPerSecond() {
        long millis = Math.max(1L, elapsed.toMillis());
        return (lineCount * 1000.0) / millis;
    }

    public static List<String> formatReport(List<RenderJob> jobs) {
        return jobs.stream()
                .filter(job -> job.lineCount() > 0)
                .map(job -> String.format(
                        "[%s] %d lines rendered in %d ms (%.1f lines/sec)",
                        job.documentId(),
                        job.lineCount(),
                        job.elapsed().toMillis(),
                        job.linesPerSecond()))
                .collect(Collectors.toList());
    }
}
```

---

## 6. Links and References

- Visit the [Official Neovim Documentation](https://neovim.io)
- Explore the [Kitty Terminal Graphics Protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/)
- Check out [super-markdown.nvim Specification](./SPEC.md)

---

## 7. Deep Architecture Hierarchy (Testing `zr` and `zm` Folds)

This section provides a complete 6-level deep heading hierarchy (H1 → H2 → H3 → H4 → H5 → H6) to exercise progressive outline folding, `zm` (fold more), `zr` (fold less), `zM` (collapse all), `zR` (expand all), and cross-view synchronization between the Table of Contents sidebar, editor view, and preview pane.

### 7.1 Distributed Agent Cluster & Consensus

The distributed agent cluster manages multi-model consensus, task dispatching, and state machine replication.

#### 7.1.1 Consensus Engine & State Machine

Distributed log replication based on a modified Raft consensus protocol with dynamic peer configuration.

##### 7.1.1.1 Raft Leader Election Protocol

Leader election handles node failure detection, lease negotiation, and split-brain prevention under network partitions.

###### 7.1.1.1.1 Heartbeat Interval & Lease Renewal Constraints

Heartbeat intervals must be strictly tuned between 150ms and 300ms to guarantee timely failure detection without causing spurious elections:

- Base heartbeat tick: 50ms interval
- Election timeout jitter: uniform `rand(150, 300)` ms
- Leader lease TTL: 250ms with atomic CAS renewal in shared memory

###### 7.1.1.1.2 Split-Brain Prevention Quorum Thresholds

A valid quorum requires a strict mathematical majority of active voting cluster nodes:

$$Q = \lfloor N/2 \rfloor + 1$$

In case of network partition, any partition with fewer than $Q$ nodes drops immediately to read-only follower mode to preserve consistency.

##### 7.1.1.2 WAL Log Replication Pipeline

Write-Ahead Log (WAL) records are streamed asynchronously to follower nodes using zero-copy memory buffers.

###### 7.1.1.2.1 Batch Pipeline Sharding Rules

Incoming log streams are partitioned by hashing the entity correlation ID:

- Hash algorithm: MurmurHash3 (64-bit seed)
- Segment rollover threshold: 64 MB per file
- Compression codec: Zstandard level 3 for active segments, level 19 for cold archive tier

#### 7.1.2 Vector Indexing & Memory Subsystem

Real-time retrieval augmented generation indexing for agent scratchpads, long-term memory, and codebase graphs.

##### 7.1.2.1 HNSW Graph Optimization Strategy

Hierarchical Navigable Small World graphs are maintained in memory with background disk serialization.

###### 7.1.2.1.1 Quantization & SIMD Vector Alignment

Vectors are quantized using product quantization (PQ8) with AVX-512 distance calculation kernels:

- Vector dimensions: 1536 floating-point values
- Sub-vector quantization: 8 dimensions per codebook
- Memory alignment: 64-byte boundaries for zero-penalty SIMD cacheline loading

---

## 8. Extensive Bullet & List Inline Rendering Showcase

This section exercises every unordered bullet, ordered list, checkbox, inline formatting, link, BDD step, and divider edge case to verify that **zero leading characters are ever eaten** in inline rendering.

### 8.1 Bullet Markers, Deep Nesting & Edge Cases

- Standard dash bullet item
* Standard asterisk bullet item
+ Standard plus bullet item
  - Level 2 nested bullet (2-space indent)
    - Level 3 nested bullet (4-space indent)
      - Level 4 nested bullet (6-space indent)
        - Level 5 nested bullet wrapping icon cycle (8-space indent)
-  Double space after dash marker
-   Triple space after dash marker
- a
- ab
- abc
- 🚀 Rocket launch at bullet start
- 日本語テスト multibyte bullet start
- élan vital accented bullet start
- - Leading dash inside bullet text
- -- Double dash inside bullet text
- * Leading asterisk inside bullet text
- + Leading plus inside bullet text
- > Leading greater-than inside bullet text
- # Leading hash inside bullet text
- | Leading pipe inside bullet text

### 8.2 Key-Value Contrast & Inline Formatting at Bullet Start

- **Key**: Standard bold key-value item
- **Key** - Dash-separated bold key-value item
- **Key** : Spaced-colon bold key-value item
- **Key:** Colon inside bold markers
- **A**: Single-character bold key
- **AB**: Two-character bold key
- **Bold lead-in** followed by regular prose
- *Italic start* followed by regular prose
- _Underscore italic_ followed by regular prose
- __Double underscore bold__ followed by regular prose
- ~~Strikethrough start~~ followed by regular prose
- `inline_code` at bullet start
- ``double `backtick` code`` at bullet start
- `[literal_link](https://example.com)` preserved inside inline code
  - **Nested Key**: Nested key-value item with indent guide
    - **Deep Key** - Deep nested key-value item

### 8.3 Links, Single-Character Brackets & Nested Checkboxes

- [Official Neovim](https://neovim.io) link right after bullet
- [A](https://example.com/a) single-letter link must not be treated as a checkbox
- [x](https://example.com/x) link labeled x must not be treated as a checkbox
- [1] Numbered bracket citation must not be eaten as a checkbox
- [a] Lettered bracket option must not be eaten as a checkbox
- [foo] Multi-character bracket tag must remain intact
- [ ] Top-level unchecked task
  - [x] Nested completed task with indent guide
    - [/] Deep nested in-progress task
      - [!] Deep nested urgent blocker
      - [?] Deep nested open question
      - [-] Deep nested canceled task

### 8.4 Ordered Lists, BDD Steps & Horizontal Rules

1. First ordered item
2. **Ordered Key**: Key-value contrast inside ordered list
  1. Nested ordered sub-item (2-space indent)
    1. Deep nested ordered sub-item (4-space indent)
10. Double-digit ordered list item
- Given a markdown buffer with inline rendering enabled
- When bullets contain bold, code, links, or nested hierarchy
- Then every character of every bullet renders intact
- And no leading characters are ever eaten
- But spaced horizontal rules still render as dividers

- - -

* * *
