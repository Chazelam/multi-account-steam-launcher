# multi-account-steam-launcher
[English](README.en.md) | **Русский**

Запуск Steam- и не-Steam-игр под нужным запомненным аккаунтом на Linux.
CLI: переключение аккаунтов, запуск игры без показа окна Steam, запуск
не-Steam игр через Proton под привязанным аккаунтом, запуск Proton-игр
без Steam.

GUI нет. Интерфейс сейчас - CLI и класс `Steam` в `steam.py`; будущий UI
вызывает тот же CLI/класс, логику запуска не дублирует.

## Требования

- Linux, Python ≥ 3.10 (используется только стандартная библиотека).
- Steam в `PATH` (бинарник `steam`, параметр `steam_binary`).
- Для каждого аккаунта - хотя бы один ручной вход через GUI Steam с
  включённым «Remember me» (см. [Ограничения](#ограничения)).
- Необязательно: Hyprland + `hyprctl` - для скрытия окон Steam
  (см. [Поведение на Hyprland](#поведение-на-hyprland)).

## Настройка

```bash
cp config.example.py config.py   # config.py в .gitignore, в репозиторий не попадает
$EDITOR config.py
```

`config.py` - только данные, импортируется из `_main()` в `steam.py`.
При переносе в отдельный репозиторий публиковать `config.example.py`,
не `config.py`: в нём SteamID64, домашние пути и команды запуска.

| Переменная | Тип | Назначение |
|---|---|---|
| `steam_path` | str | Каталог установки Steam (`~/.local/share/Steam`), `~` раскрывается |
| `steam_accounts` | `{steamid64: {"name": alias}}` | Аккаунты. Необязательные ключи `"username"`/`"login"` переопределяют `AccountName` из `loginusers.vdf` при разрешении идентификатора |
| `steam_games` | `{имя: {"game_id": appid, "account_id": steamid64}}` | Игры из Steam |
| `non_steam_games` | `{имя: {"command", "dir", "env", "account_id"}}` | Не-Steam запуск (shell-команда). Steam обязан работать под `account_id` (проверка лицензии) |
| `proton_games` | `{имя: {"command", "dir", "env"}}` | Только Proton + свой префикс. Аккаунт и клиент Steam не нужны |

Поля не-Steam/Proton записей: `command` - строка shell-команды
(исполняется через `shell=True`, кавычки внутри обязательны),
`dir` - рабочий каталог (несуществующий = `FileNotFoundError`),
`env` - дополнительные переменные окружения поверх текущих,
`~` в значениях раскрывается. В `non_steam_games` дополнительно
используется `account_id`; запись `proton_games` аккаунта не имеет.

Имена игр - ключи конфига (например, `Elden_Ring`), не отображаемые
имена из Steam.

## Использование

```bash
python3 steam.py <GameName>           # запустить игру по имени из config.py
python3 steam.py --switch <account>   # открыть Steam под этим аккаунтом, без игры
python3 steam.py --list               # аккаунты и игры из конфига, пометка текущего аккаунта
```

Идентификатор аккаунта для `--switch` - любая из форм: SteamID64,
alias (`name` из `steam_accounts`) или `AccountName` из
`loginusers.vdf` (метод `Steam.resolve_account`).

Примеры:

```bash
./steam.py --list
./steam.py --switch main
./steam.py Elden_Ring
./steam.py Arknights          # proton-игра: Steam не запускается
```

Возвращаемый код: `0` при успехе, `1` при неверном числе аргументов
(печатается usage). Ошибки запуска - исключения Python с трассировкой
и ненулевым кодом (см. [Диагностика](#диагностика)).

### Как запускается игра

| Тип записи | Что происходит |
|---|---|
| `steam_games` | При необходимости - переключение аккаунта. Холодный старт: `-applaunch <appid>` в том же запуске клиента. Тёплый старт (клиент уже под нужным аккаунтом): `-applaunch` форвардером уже работающему клиенту |
| `non_steam_games` | `open_steam(account_id)`, затем detached shell-команда в `dir` с `env` |
| `proton_games` | Сразу detached shell-команда. Steam не трогается |

### Использование как библиотеки

```python
from steam import Steam
from config import non_steam_games, proton_games, steam_accounts, steam_games, steam_path

steam = Steam(steam_path=steam_path, steam_accounts=steam_accounts,
              steam_games=steam_games, non_steam_games=non_steam_games,
              proton_games=proton_games)

steam.launch_game("Elden_Ring")        # имя из любого из трёх словарей игр
steam.switch_account("main")           # alias, SteamID64 или AccountName
steam.get_current_steam_account()      # SteamID64 текущего аккаунта или None
steam.resolve_account("main")          # -> SteamID64
```

Конструктор `Steam(steam_path, steam_accounts, steam_games,
non_steam_games, proton_games=None, steam_binary="steam",
silent=True)`. `silent=True` - запуск клиента с `-silent -nofriendsui`
(только при холодном старте, см. Архитектуру) и на Hyprland - скрытие
окон Steam.

## Переключение аккаунта

Пароль нигде не хранится, не вводится и не передаётся в командной строке.
Работает штатное «Remember me» Steam: токен запомненного входа лежит в
`<steam_path>/config/loginusers.vdf`, а ровно один аккаунт помечен
`AutoLogin=1` - клиент при старте автоматически входит в него.

Смена аккаунта:

1. Steam останавливается (`steam -shutdown`, при игнорировании -
   `SIGTERM`, затем `SIGKILL`).
2. В `loginusers.vdf` флаги `AutoLogin`/`MostRecent` выставляются
   только целевому аккаунту; в `registry.vdf` - `AutoLoginUser=<AccountName>`.
   Оба хранилища обязаны согласовываться: одно только переключение
   в `loginusers.vdf` клиент откатывает через несколько секунд после старта.
3. Клиент запускается заново, актуальность аккаунта проверяется по
   тем же файлам; несовпадение = `RuntimeError`.

## Поведение на Hyprland

При `silent=True` и наличии `hyprctl` отдельный процесс
(`steam.py --hide-steam-windows`, 90 с) уводит окна класса `steam`
на `special:steamhidden`, не меняя текущий workspace и фокус.
Останавливается при появлении окна игры, при окне, которое нужно
пользователю (заголовок: `sign in`, `log in`, `steam guard`,
`verification`/`code`, `error`, `warning`, `failed`), или по таймауту.
Окна `steamwebhelper` не трогаются. Окно может
мелькнуть на интервал опроса. Вне Hyprland остаётся только
`-silent`. `--hide-steam-windows` - внутренний режим, не пользовательская команда.

## Ограничения

- Только Linux. Пути, `loginusers.vdf`/`registry.vdf`, `pidof` - Linux-специфика.
- Первый вход в аккаунт - вручную через GUI Steam с «Remember me»:
  скриптуемого ввода пароля и Steam Guard нет. Без запомненного токена
  запуск падает с `RuntimeError` (см. Диагностику).
- Правка `loginusers.vdf` допустима только при остановленном клиенте:
  при выходе клиент переписывает файл.
- `-silent` действует только на запуск, создающий клиент; на форвардере
  к уже работающему клиенту Steam его игнорирует (поэтому холодный
  старт с игрой передаёт `-applaunch` в исходной команде).

## Диагностика

| Сообщение | Причина | Действие |
|---|---|---|
| `loginusers.vdf not found: ...` | Нет файла в `<steam_path>/config/` | Проверить `steam_path` в `config.py` |
| `Account ... is not in loginusers.vdf` / `has no remembered password` | Нет входа с «Remember me» | Войти один раз через GUI Steam с «Remember me» |
| `Unknown Steam account: ...` | Идентификатор не разрешился | SteamID64, `name` из конфига или `AccountName` |
| `Steam failed to start within timeout` | Клиент не поднялся за 30 с | Проверить `steam` в `PATH`, запуск вручную |
| `Steam started but current account is ..., expected ...` | Клиент переписал маркеры обратно | Проверить `AutoLoginUser` в `registry.vdf` |
| `Game '...' not found in game lists` | Имени нет в конфиге | `./steam.py --list` |
| `Working directory not found: ...` | `dir` записи не существует | Исправить `dir` в `config.py` |
| `Steam client not found: ...` | Бинарник не в `PATH` | Установить Steam или передать `steam_binary` |
