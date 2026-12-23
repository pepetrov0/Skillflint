# Skillflint

*Shows the cheapest thing to craft next to level a profession to 450*

![WoW 3.3.5a (WotLK)](https://img.shields.io/badge/WoW-3.3.5a%20WotLK-a335ee?style=flat-square)
![Version](https://img.shields.io/badge/version-0.1.0-6f42c1?style=flat-square)

[Features](#features) • [Installation](#installation) • [Usage](#usage) • [Limitations](#limitations) • [Development](#development)

Skillflint is a small addon for World of Warcraft: Wrath of the Lich King (3.3.5a). It adds a panel beside the profession window that says what to buy and craft next, using only recipes you know.

## Features

- **Cheapest next step**: picks what to craft for the next 10 skill points, mixing recipes when cheap auctions run out
- **Sub-crafts**: crafts an intermediate material when that is cheaper than buying it
- **Counts what you own**: materials in your bags, bank and guild bank are valued at what they would sell for
- **Shopping list**: what to take from the bank and guild bank, and what to buy from the auction house or a vendor
- **Searches only what matters**: just the items your recipes need are looked up on the auction house
- **Custom skill rates**: set how many points your server gives per skill-up
- **No dependencies**: fits next to the Blizzard or ElvUI profession window

## Installation

1. Download the source archive of the [latest release](https://github.com/pepetrov0/Skillflint/releases), or clone this repository.
2. Put the folder in `Interface/AddOns/`, and make sure it is named `Skillflint`.
3. Restart the game client and enable **Skillflint** in the AddOns list.

## Usage

1. Open your profession window, so your recipes are read.
2. Visit the auction house. Prices are searched when you open it.
3. Open your bank and guild bank once if you have materials there, and any vendor that sells reagents.
4. Open the profession window again: buy and grab what the panel lists, then craft in the order shown.

| Command | What it does |
| --- | --- |
| `/sf mult <n>` | Set the skill points per skill-up (saved per realm, default 1) |
| `/sf scan` | At the auction house, search all prices again and pick a new target |

`/skillflint` works the same as `/sf`.

> [!NOTE]
> Prices are never saved. Visit the auction house again after you log out or `/reload`.

## Limitations

- Only recipes you already know are suggested; the addon does not know what a trainer offers.
- A cooldown is only visible while it is running, so a ready transmute can be suggested in bulk.
- Guild bank daily withdrawal limits are ignored beyond "none left".

## Development

The test runs outside the game against a stubbed WoW API. From the addon folder:

```bash
lua5.1 test.lua
```

It prints `ok` when everything passes.
