# Skillflint

*Shows the cheapest thing to craft next to level a profession to 450*

![WoW 3.3.5a (WotLK)](https://img.shields.io/badge/WoW-3.3.5a%20WotLK-a335ee?style=flat-square)
![Version](https://img.shields.io/badge/version-1.0.2-6f42c1?style=flat-square)

[Features](#features) • [Installation](#installation) • [Usage](#usage) • [Limitations](#limitations) • [Development](#development) • [License](#license)

Skillflint is a small addon for World of Warcraft: Wrath of the Lich King (3.3.5a). It adds a panel beside the profession window that says what to buy and craft next, using only recipes you know.

## Features

- **One recipe at a time**: picks the cheapest per skill point, and keeps checking for a cheaper one as you go
- **Sub-crafts**: crafts an intermediate material when that is cheaper than buying it
- **Counts what you own**: materials in your bags, bank, guild bank and mailbox are valued at what they would sell for
- **One list to work through**: what to buy, grab, craft and when to check the trainer, numbered in order
- **Searches only what matters**: just the items needed by the profession you opened last are looked up on the auction house
- **Custom skill rates**: set how many points your server gives per skill-up
- **No dependencies**: fits next to the Blizzard or ElvUI profession window

## Installation

1. Download the source archive of the [latest release](https://github.com/pepetrov0/Skillflint/releases), or clone this repository.
2. Put the folder in `Interface/AddOns/`, and make sure it is named `Skillflint`.
3. Restart the game client and enable **Skillflint** in the AddOns list.

## Usage

1. Open your profession window, so your recipes are read. Open your other professions too if they can craft materials for it, and the one you are leveling last.
2. Visit the auction house. Missing prices for the profession you opened last, and those older than an hour, are searched when you open it. Open another profession there to search its prices.
3. Open your bank and guild bank once if you have materials there, and your mailbox if some are there. Common vendor reagents have built-in prices; open a vendor to use its own prices or to add other items.
4. Open the profession window again and follow the panel.

The panel is one numbered list; each place is its own step, and steps with nothing to do are left out:

1. **Buy on auction**, **Buy from vendor**: the materials for a batch of about 10 skill points: 10 crafts of an orange recipe, 14 of a yellow one, 40 of a green one. With a skill rate set, those points are divided by it and rounded up, so at 3 an orange recipe takes 4 crafts.
2. **Grab from mailbox**, **bank**, **guild bank**: what you already own or have just bought.
3. **Craft**: the intermediate materials first, then the recipe itself.
4. **Check trainer**: for new recipes or the next rank. Once a batch is finished, the panel shows only the step "1. Visit trainer" until you visit a profession trainer; then the next recipe appears.

Entries disappear as you complete them. Another recipe can still be picked until your first buyout or craft; after that the batch is kept to its end. No new batch is picked while the auction house is being searched.

| Command | What it does |
| --- | --- |
| `/sf mult <n>` | Set the skill points per skill-up (saved per realm, default 1) |
| `/sf scan` | At the auction house, search all prices again and drop the current batch |
| `/sf export` | Show what the vendors you visited sell, as base64 text to copy |

`/skillflint` works the same as `/sf`.

> [!NOTE]
> Only the skill rate and the `/sf export` list are saved. After you log out or `/reload`, open your profession windows and visit the auction house again; nothing is searched until you have opened one.

## Limitations

- Only recipes you already know are suggested; the addon does not know what a trainer offers.
- A recipe with a cooldown is planned one craft at a time. The cooldowns are those of the 3.3.5 client; a server that changed them is not detected.
- A buyout is counted as bought right away. If it failed, opening the mailbox corrects the amount, and `/sf scan` the prices.
- Guild bank daily withdrawal limits are ignored beyond "none left".

## Development

The test runs outside the game against a stubbed WoW API. From the addon folder:

```bash
lua5.1 test.lua
```

It prints `ok` when everything passes.

## License

[MIT](LICENSE)
