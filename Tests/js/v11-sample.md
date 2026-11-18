---
title: "Diptych v1.1 sample"
author: Jane Doe
tags: [markdown, preview, "release notes"]
draft: false
summary: >
  Folded text that
  continues here.
meta:
  version: 1.1
  channel: stable
categories:
  - editors
  - tools
---

# Callouts

> [!NOTE]
> Useful information that users should know.

> [!TIP]
> Helpful advice, with **bold** and `code`.

> [!IMPORTANT]
> Key information.

> [!WARNING]
> Urgent info that needs attention.
>
> A second paragraph.

> [!CAUTION]
> Negative potential consequences.

> [!UNKNOWN]
> This stays an ordinary blockquote.

# Maths

Inline $E = mc^2$ and costs of $5 and $10 stay text.

$$
\int_0^1 x^2\,dx = \frac{1}{3}
$$

```math
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}
```

# Diagrams

```mermaid
flowchart LR
  A[Write] --> B{Preview}
  B -->|yes| C[Ship]
  B -->|no| A
```

```mermaid
sequenceDiagram
  Alice->>Bob: Hello
```

```mermaid
this is not a diagram
```
