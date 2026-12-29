# nython: python
# A text adventure engine: dataclasses (frozen, slots-free, field defaults, __post_init__), Enum/Flag/auto,
# structural pattern matching for commands, typing (Protocol, Optional, TypedDict), generators for the
# scripted play-through and an event log, functools.singledispatch, a state machine with a transition table.
from __future__ import annotations
import enum, functools, itertools, json
from dataclasses import dataclass, field, asdict, replace
from typing import Optional, Protocol, TypedDict, Iterator


class Dir(enum.Enum):
    NORTH = "n"
    SOUTH = "s"
    EAST = "e"
    WEST = "w"

    @property
    def opposite(self):
        return {Dir.NORTH: Dir.SOUTH, Dir.SOUTH: Dir.NORTH, Dir.EAST: Dir.WEST, Dir.WEST: Dir.EAST}[self]


class Flag(enum.Flag):
    NONE = 0
    LIT = enum.auto()
    LOCKED = enum.auto()
    DANGEROUS = enum.auto()


class State(enum.Enum):
    EXPLORING = enum.auto()
    FIGHTING = enum.auto()
    WON = enum.auto()
    DEAD = enum.auto()


@dataclass(frozen=True)
class Item:
    name: str
    weight: int = 1
    tags: tuple = ()


@dataclass
class Room:
    name: str
    flags: Flag = Flag.LIT
    exits: dict = field(default_factory=dict)
    items: list = field(default_factory=list)

    def __post_init__(self):
        self.name = self.name.title()


@dataclass
class Player:
    room: str
    hp: int = 10
    bag: list = field(default_factory=list)
    state: State = State.EXPLORING
    log: list = field(default_factory=list)

    @property
    def load(self):
        return sum(i.weight for i in self.bag)


class Saved(TypedDict):
    room: str
    hp: int
    bag: list


class Renderer(Protocol):
    def render(self, text: str) -> str: ...


class Plain:
    def render(self, text):
        return text


class Shout:
    def render(self, text):
        return text.upper()


def build_world() -> dict:
    rooms = {r.name.lower(): r for r in (
        Room("hall", items=[Item("lamp", 2, ("light",))]),
        Room("cellar", Flag.LOCKED | Flag.DANGEROUS, items=[Item("key", 1), Item("gold", 3, ("treasure",))]),
        Room("library", Flag.NONE, items=[Item("book", 3), Item("scroll")]),
        Room("garden", items=[Item("rose", 1, ("plant",))]),
    )}

    def link(a, d, b):
        rooms[a].exits[d] = b
        rooms[b].exits[d.opposite] = a

    link("hall", Dir.NORTH, "library")
    link("hall", Dir.EAST, "garden")
    link("hall", Dir.SOUTH, "cellar")
    return rooms


TRANSITIONS = {
    (State.EXPLORING, "enter_danger"): State.FIGHTING,
    (State.FIGHTING, "flee"): State.EXPLORING,
    (State.FIGHTING, "die"): State.DEAD,
    (State.EXPLORING, "win"): State.WON,
}


def fire(p: Player, event: str) -> None:
    nxt = TRANSITIONS.get((p.state, event))
    if nxt is None:
        p.log.append("invalid event %s in %s" % (event, p.state.name))
    else:
        p.log.append("%s -> %s" % (p.state.name, nxt.name))
        p.state = nxt


class Game:
    def __init__(self, renderer: Renderer):
        self.world = build_world()
        self.p = Player("hall")
        self.r = renderer

    def say(self, s: str) -> str:
        return self.r.render(s)

    def step(self, line: str) -> str:
        room = self.world[self.p.room]
        match line.split():
            case ["look"]:
                if Flag.LIT not in room.flags and not any("light" in i.tags for i in self.p.bag):
                    return self.say("it is dark")
                return self.say("%s: exits %s; items %s" % (room.name, sorted(d.value for d in room.exits), [i.name for i in room.items]))
            case ["go", ("n" | "s" | "e" | "w") as d]:
                target = room.exits.get(Dir(d))
                if target is None:
                    return self.say("no exit")
                dest = self.world[target]
                if Flag.LOCKED in dest.flags:
                    if not any(i.name == "key" for i in self.p.bag):
                        return self.say("locked")
                    dest.flags &= ~Flag.LOCKED
                self.p.room = target
                if Flag.DANGEROUS in dest.flags:
                    fire(self.p, "enter_danger")
                    self.p.hp -= 4
                return self.say("you are in the %s" % dest.name)
            case ["take", name]:
                for it in room.items:
                    if it.name == name:
                        if self.p.load + it.weight > 6:
                            return self.say("too heavy")
                        room.items.remove(it)
                        self.p.bag.append(it)
                        return self.say("taken " + name)
                return self.say("no " + name)
            case ["drop", name] if any(i.name == name for i in self.p.bag):
                it = next(i for i in self.p.bag if i.name == name)
                self.p.bag.remove(it)
                room.items.append(it)
                return self.say("dropped " + name)
            case ["flee"]:
                fire(self.p, "flee")
                self.p.room = "hall"
                return self.say("you run")
            case ["inv"]:
                return self.say(", ".join(sorted(i.name for i in self.p.bag)) or "empty")
            case ["win"] if any("treasure" in i.tags for i in self.p.bag) and self.p.room == "hall":
                fire(self.p, "win")
                return self.say("treasure home!")
            case []:
                return ""
            case _:
                return self.say("what?")


def script() -> Iterator[str]:
    yield from ["look", "take lamp", "go n", "look", "take book", "take scroll", "take scroll", "go s", "go s", "go s"]
    yield from ["go s", "go s"]
    yield "go s"          # locked: no key
    yield from ["go e", "take rose", "go w", "drop rose", "inv"]
    yield from ["dance", "", "go s"]


@functools.singledispatch
def describe(x):
    return "thing"


@describe.register
def _(x: int):
    return "int"


@describe.register(list)
def _(x):
    return "list of %d" % len(x)


def main():
    g = Game(Plain())
    transcript = []
    for cmd in itertools.islice(script(), 40):
        transcript.append((cmd, g.step(cmd)))
    for c, r in transcript:
        print("> %-10s %s" % (c, r))
    print("state:", g.p.state, "hp:", g.p.hp, "load:", g.p.load, "room:", g.p.room)
    print("log:", g.p.log)
    # the cellar needs a key: fetch it by cheating through the world model
    cellar = g.world["cellar"]
    print("cellar flags:", cellar.flags, "bool(LOCKED in flags):", Flag.LOCKED in cellar.flags)
    g.p.bag.append(Item("key"))
    print(g.step("drop book"), "|", g.step("drop scroll"), "| load", g.p.load)
    print(g.step("go s"), "| hp", g.p.hp, "| state", g.p.state.name)
    print(g.step("take gold"), "|", g.step("take gold"))
    print(g.step("flee"), "|", g.p.state.name)
    print(g.step("win"), "|", g.p.state.name)
    saved: Saved = {"room": g.p.room, "hp": g.p.hp, "bag": [asdict(i) for i in g.p.bag]}
    blob = json.dumps(saved, sort_keys=True)
    print("saved:", blob)
    again = json.loads(blob)
    print("bag restored:", [Item(**d) if False else d["name"] for d in again["bag"]])
    it = Item("x", 2)
    print("frozen:", end=" ")
    try:
        it.weight = 5
    except Exception as e:
        print(type(e).__name__)
    print("replace:", replace(it, weight=9), it == Item("x", 2), hash(it) == hash(Item("x", 2)))
    print("shout:", Game(Shout()).step("look"))
    print("dispatch:", describe(3), describe([1, 2]), describe("s"))
    print("flags:", Flag.LIT | Flag.DANGEROUS, list(Flag), Dir("n"), Dir.EAST.opposite)
    assert g.p.state is State.WON
    print("OK")


main()
