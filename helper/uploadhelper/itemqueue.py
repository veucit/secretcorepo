"""The upload list exported by the plugin ("Copy list for the helper"), plus progress.

Progress (which titles are done) is saved next to the helper so a restart picks up where
Noah left off. Matching is by title, ignoring case and extra spaces.
"""

import json
import os
import re
from dataclasses import dataclass, field

FORMAT = "secretco-upload-queue"


class QueueError(Exception):
    pass


def norm(title):
    return re.sub(r"\s+", " ", (title or "").strip()).lower()


@dataclass
class Item:
    title: str
    description: str
    category: str
    creator: str
    group_id: int
    price: object = None
    style: str = ""
    color: str = ""


@dataclass
class Queue:
    items: list
    group_name: str
    group_id: int
    done: set = field(default_factory=set)
    current: int = 0  # index of the item we're on

    @classmethod
    def from_text(cls, text):
        text = (text or "").strip()
        if not text:
            raise QueueError("The clipboard is empty. In Studio click 'Copy list for the helper', press Ctrl+C, then Load list.")
        try:
            data = json.loads(text)
        except ValueError:
            raise QueueError("That isn't the helper list. In Studio click 'Copy list for the helper', press Ctrl+C, then Load list.")
        if not isinstance(data, dict) or data.get("format") != FORMAT:
            raise QueueError("That isn't the helper list (wrong format).")
        if data.get("version") != 1:
            raise QueueError("This list is from a newer plugin. Update the helper.")
        group = data.get("group") or {}
        items = []
        for i, raw in enumerate(data.get("items") or [], start=1):
            if not isinstance(raw, dict):
                raise QueueError(f"Item {i} is damaged.")
            title = str(raw.get("title") or "").strip()
            if not title:
                raise QueueError(f"Item {i} has no title.")
            if len(title) > 100:
                raise QueueError(f"Item {i}'s title is too long.")
            items.append(Item(
                title=title,
                description=str(raw.get("description") or ""),
                category=str(raw.get("category") or "Hair"),
                creator=str(raw.get("creator") or group.get("name") or ""),
                group_id=int(raw.get("groupId") or group.get("id") or 0),
                price=raw.get("price"),
                style=str(raw.get("style") or ""),
                color=str(raw.get("color") or ""),
            ))
        if not items:
            raise QueueError("The list is empty - everything is already marked uploaded in Studio.")
        titles = [norm(i.title) for i in items]
        if len(set(titles)) != len(titles):
            raise QueueError("Two items have the same title. Rename one in Studio so I can tell them apart.")
        return cls(items=items, group_name=str(group.get("name") or ""), group_id=int(group.get("id") or 0))

    def categories(self):
        out = []
        for i in self.items:
            if i.category not in out:
                out.append(i.category)
        return out

    def creators(self):
        out = []
        for i in self.items:
            if i.creator not in out:
                out.append(i.creator)
        return out

    def find(self, title):
        key = norm(title)
        for idx, item in enumerate(self.items):
            if norm(item.title) == key:
                return idx
        return None

    def is_done(self, idx):
        return norm(self.items[idx].title) in self.done

    def mark_done(self, idx):
        self.done.add(norm(self.items[idx].title))

    def next_pending(self, start=0):
        n = len(self.items)
        for step in range(n):
            idx = (start + step) % n
            if not self.is_done(idx):
                return idx
        return None

    def remaining(self):
        return sum(1 for i in range(len(self.items)) if not self.is_done(i))

    # progress file ---------------------------------------------------------------------
    def load_progress(self, path):
        if os.path.exists(path):
            try:
                with open(path, "r", encoding="utf-8") as f:
                    self.done = set(json.load(f).get("done", []))
            except (ValueError, OSError):
                self.done = set()
        first = self.next_pending(0)
        self.current = first if first is not None else 0

    def save_progress(self, path):
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"done": sorted(self.done)}, f, indent=1)
        os.replace(tmp, path)
