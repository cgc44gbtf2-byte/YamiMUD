# Translations

*(1.0.30)* The game is in English. It can be shown in another language where someone has translated it, and in English everywhere else.

This is the groundwork: character creation goes through it today, and packs can use it for anything. The rest of the engine's text moves over as it is needed; nothing had to be rewritten.

## Choosing a language

```yaml
localization:
  locale: es        # en by default
```

It is the whole server's language. Any language but English needs the `i18n` gem on the server:

```sh
gem install i18n
```

Without it the game stays in English and the log says why. English needs no gem, and none is loaded.

## Translating

One YAML file for each language, everything under its code:

```yaml
# content/my_pack/locales/es.yml
es:
  my_pack:
    shop:
      sold: "Vendes %{item}."
      coins:
        one: "%{count} moneda"
        other: "%{count} monedas"
```

- **A pack's files** are in its own `locales/` folder. They load, reload and go with the pack.
- **The engine's text** to translate is listed in `lib/yamimud/locales/en.yml`. Put the translation in a pack's file, under `yamimud:`.
- Keys are lower-case words. Text is quoted. Leave `%{name}` as it is; colour tags such as `{red}` work.
- Code can't be put in these files: only text is read.
- A file that is wrong stops the pack from loading, naming the file, as any mistake in a pack does.

## In a pack

```ruby
api.t("my_pack.shop.sold", "You sell %{item}.", item: item.name)
api.t("my_pack.shop.coins", "%{count} coins", count: 3)
```

The English stays in the code, beside its use. A lookup tries the language, its parent (`pt` for `pt-BR`), the English files, then the English in the code. A translation that is missing, or that names a value it isn't given, shows the English: never an error.

`engine.localization.missing("es")` lists what a language still lacks.

Help topics and NPCs' words are content: a pack can pass them through `api.t` where it builds them.
