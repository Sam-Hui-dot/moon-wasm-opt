"""Account for every wire byte, including enclosing length changes."""

import hashlib

from component_fixtures import HEADER, uleb


def read_uint(data, pos):
    value = 0
    for shift in range(0, 35, 7):
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128 and value < 1 << 32:
            return value, pos
    raise ValueError("invalid u32")


def profile(data):
    sections, hashes = {}, {}

    def walk(raw, path, component):
        if not raw.startswith(HEADER if component else b"\0asm\1\0\0\0"):
            raise ValueError("bad header")
        if not component:
            hashes[path] = hashlib.sha256(raw).hexdigest()
        sections[path + "/header"] = 8
        pos = net = 8
        counts = {}
        while pos < len(raw):
            kind = raw[pos]
            length, start = read_uint(raw, pos + 1)
            end = start + length
            if end > len(raw):
                raise ValueError("truncated section")
            payload = raw[start:end]
            label = str(kind)
            if kind == 0:
                n, offset = read_uint(payload, 0)
                label = "custom:" + payload[offset:offset+n].decode("utf-8")
            elif component and kind in (1, 4):
                label = "core" if kind == 1 else "child"
            elif not component and kind == 10:
                label = "code"
            index = counts.get(label, 0)
            counts[label] = index + 1
            key = f"{path}/{label}[{index}]"
            if component and kind in (1, 4):
                sections[key + "/envelope"] = start - pos
                inner = walk(payload, key, kind == 4)
                net += 1 + len(uleb(inner)) + inner
            else:
                sections[key] = end - pos
                if kind:
                    net += end - pos
            pos = end
        return net

    net = walk(data, "root", True)
    if sum(sections.values()) != len(data):
        raise ValueError("unaccounted bytes")
    return {"sections": sections, "without_custom": net, "cores": hashes}


def markdown(timings):
    lines = ["# W26 · WASI 0.2 逐段账本", "",
             "各格按 W25 / W26 / Binaryen 拆装顺序列出完整字节数，括号为 W26 减 Binaryen。"
             "段大小包含编号和长度字段。Core 行不含父级封装头。净大小递归扣除所有自定义段，再重算嵌套长度。"
             "编号按二进制出现次序从 0 开始。未列出的自定义段（含 DWARF）均为 0 B。", ""]
    for name, rows in timings.items():
        lines.extend([f"## {name}", "", "| 区域 | -O1 | -O2 | -Oz |", "|---|---:|---:|---:|"])
        keys = list(dict.fromkeys(k for row in rows.values() for method in ("w25", "moon", "split")
                                  for k in row[method]["profile"]["sections"]))

        def add(label, value):
            cells = []
            for pair in rows.values():
                a, b, c = (value(pair[m]) for m in ("w25", "moon", "split"))
                cells.append(f"{a} / {b} / {c} ({b-c:+})")
            lines.append(f"| {label} | " + " | ".join(cells) + " |")

        def section(label, selected):
            add(label, lambda r: sum(r["profile"]["sections"].get(k, 0) for k in selected))

        add("**完整组件**", lambda r: r["bytes"])
        add("**净大小**", lambda r: r["profile"]["without_custom"])
        section("所有自定义段", [k for k in keys if "/custom:" in k])
        section("所有 Code 段", [k for k in keys if "/code[" in k])
        section("组件结构（含所有封装头）", [k for k in keys if "/custom:" not in k and
                                  ("/core[" not in k or k.endswith("/envelope"))])
        for key in keys:
            if "/custom:" in key and "/core[" not in key:
                section(f"`{key}`", [key])
        for header in keys:
            if "/core[" not in header or not header.endswith("/header"):
                continue
            core = header.removesuffix("/header")
            members = [k for k in keys if k.startswith(core + "/") and not k.endswith("/envelope")]
            section(f"**{core}**", members)
            section("↳ Code", [k for k in members if "/code[" in k])
            for key in members:
                if "/custom:" in key:
                    section("↳ `" + key.split("/custom:")[1] + "`", [key])
            section("↳ 其余标准段及魔数、版本", [k for k in members if "/custom:" not in k and "/code[" not in k])
        lines.append("")
    return "\n".join(lines)
