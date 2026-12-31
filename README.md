# Wakecup

<img src="Resources/Artwork/WakecupIcon.png" width="96" alt="Wakecup icon">

**AI works. Your Mac stays wide awake.** · **ИИ работает — Mac не дремлет.**

Wakecup keeps your Mac awake while your AI agent works. You can set a stop time and turn off the built-in display’s backlight to save battery.

[Download the latest release](https://github.com/makhnevvitalik/Wakecup/releases/latest)

## Contents

- [English](#english)
  - [Features](#features)
  - [Install and start](#install-and-start)
  - [Set when to stop](#set-when-to-stop)
  - [Display backlight](#display-backlight)
  - [Battery and closed lid](#battery-and-closed-lid)
  - [Settings and updates](#settings-and-updates)
  - [CLI and MCP](#cli-and-mcp)
  - [If your Mac does not sleep after Wakecup is off](#if-your-mac-does-not-sleep-after-wakecup-is-off)
  - [Privacy and license](#privacy-and-license)
- [Русский](#русский)
  - [Возможности](#возможности)
  - [Установка и первый запуск](#установка-и-первый-запуск)
  - [Когда остановить](#когда-остановить)
  - [Подсветка экрана](#подсветка-экрана)
  - [Аккумулятор и закрытая крышка](#аккумулятор-и-закрытая-крышка)
  - [Настройки и обновления](#настройки-и-обновления)
  - [CLI и MCP](#cli-и-mcp)
  - [Если Wakecup выключен, а Mac не засыпает](#если-wakecup-выключен-а-mac-не-засыпает)
  - [Приватность и лицензия](#приватность-и-лицензия)

## English

### Features

- Keep your Mac awake for 1, 3, 6 or 9 hours, until a chosen time today or in the next 30 calendar days, or until you stop it.
- Turn off the built-in display’s backlight to save battery, keep the display on, or let macOS manage it.
- Optionally keep the Mac awake with the lid closed.
- Choose whether to continue on battery and stop at a selected charge level from 10% to 90%.
- Install an optional helper to enable closed-lid mode without entering an administrator password every time.
- English and Russian interface, launch at login and GitHub update checks.

### Install and start

Wakecup requires **macOS 14 or later**.

1. Download the universal DMG from the [latest release](https://github.com/makhnevvitalik/Wakecup/releases/latest). It works on Apple Silicon and Intel.
2. Open the DMG and drag **Wakecup.app** to **Applications**.
3. Open Wakecup from Applications or Spotlight to show its window. The cup icon in the menu bar opens the same controls in a panel. With **Open at Login** enabled, Wakecup starts in the background.
4. Leave the lid open, turn off **Keep awake with lid closed**, choose **1 hour**, and click **Start**. Click **Stop** to end the timer early.

#### First-launch notes

- You can also download a ZIP archive, unpack it, and move Wakecup to **Applications**.
- macOS may block Wakecup the first time you open it. If that happens, go to **System Settings → Privacy & Security**, find the message about Wakecup, and choose **Open Anyway** if available.
- The cup icon is outlined when Wakecup is off and filled when it is active. If an orange dot appears, open the Wakecup panel to see what needs attention.

### Set when to stop

- **1 hour**, **3 hours**, **6 hours** and **9 hours** count from now when starting a session or setting a timer for an unlimited session. With a timer running, **+1 hour**, **+3 hours**, **+6 hours** and **+9 hours** extend its current end time. The last choice takes effect when you click **Apply**.
- In the **Run time** card, choose **Today**, **Tomorrow** or **Choose date…**, then enter the time in **Stop at**. Dates and times follow the macOS regional settings, including the 12- or 24-hour clock. You can type `0930` for 9:30. In 12-hour mode, also choose AM or PM. If the time has already passed, choose **Tomorrow** to keep the same time on the next day.
- **∞** or **Indefinitely** runs until you stop it manually or your power settings cause Wakecup to stop.

While Wakecup is active, changes to the end time, power, lid, thermal cutoff or display settings take effect when you click **Apply** below the header. Use **Cancel** to discard the edits. To change the closed-lid option, open the lid first. If you leave the timer alone, the end time stays the same even if macOS asks for administrator permission.

By default, Wakecup stops the session when macOS reports a critical thermal state. On the main panel, choose **Serious** under **Stop when hot** to stop at serious or critical thermal states. Wakecup restores brightness and lets macOS manage sleep again. It shows the reason and waits for you to start a new session after the Mac cools down. Choose **Do not stop** to disable Wakecup’s automatic stop after confirming the warning. The Mac’s built-in protection stays active. If you confirm the warning with **Do not show this warning again** checked, Wakecup saves that acknowledgement immediately.

### Display backlight

Quick example. While your AI agent is working, leave the lid open and turn off **Keep awake with lid closed**. Choose **3 hours** and **Backlight off**, then save a **Toggle backlight** shortcut if prompted. If you’re on battery, enable **Keep awake on battery** and set the stop threshold below the current charge. Click **Start**.

| Mode | What happens |
| --- | --- |
| **Follow macOS settings** | The display can turn off according to the macOS timer while Wakecup keeps the Mac awake. |
| **Keep on** | The display stays on while Wakecup is active. |
| **Backlight off** | A supported built-in display stays on at zero brightness after a 10-second countdown. |

To use **Backlight off** for the first time, choose the mode and save a shortcut in the **Toggle backlight** dialog. In the editor, use a letter or digit with Control, Option or Command, or F1–F20 with at least one of Shift, Control, Option or Command. Letters and digits refer to physical keys and are shown using US keyboard labels. You can change it in the **Toggle backlight** row on the main panel while the backlight is on. The editor blocks shortcuts already used by macOS and asks for confirmation if the shortcut may override a common command such as Copy or intercept text input in a keyboard layout enabled in macOS. The warning shows the current layout if affected, or another enabled layout.

During an active Wakecup session, press the shortcut from any app to turn the backlight off immediately, even during a countdown. Press it again to restore the previous brightness and display mode. The timer keeps running. If you change brightness with the system controls, Wakecup returns to the previous display mode and keeps the new brightness. If you stop or quit Wakecup while the backlight is off, it restores the saved brightness. If you have already turned the backlight on, it keeps your chosen level. A separate process can restore the backlight if the app exits unexpectedly. Wakecup leaves macOS lock-screen settings alone.

### Battery and closed lid

**Keep awake on battery** permits use without a charger. If it is off, you must connect a charger to start; disconnecting it stops Wakecup. With battery use enabled, the selected stop threshold applies while running on battery, including with the lid closed. A connected charger is not subject to that threshold.

To work with the lid closed, turn on **Keep awake with lid closed** with the lid open, and click **Start**. Confirm the macOS prompt if it appears, then wait for Wakecup to show that it is active before closing the lid. Wakecup needs administrator permission to change a system sleep setting temporarily.

If you use this mode often, stop Wakecup and click **Install** in the **Helper** row below the lid option. Confirm the macOS prompt. The helper gets permission during installation and never stores your password. Use **Configure…** in the same row to manage the helper. Installation, update and removal still require administrator permission.

After updating Wakecup, click **Update** in the **Helper** row if prompted. Wakecup installs the new helper from the app bundle. Use **Configure…** to return to password prompts or remove the helper. Stop Wakecup before updating or removing the app or helper.

Keep ventilation clear when using closed-lid mode. Wakecup requests that macOS stay awake; it cannot guarantee that every task will continue through a system shutdown or other system-enforced interruption.

### Settings and updates

Open the gear menu to change **Language**, enable **Open at Login**, or manage the icon and remaining time in the menu bar. **Show in Menu Bar** is on by default. To restore the hidden icon, open Wakecup from **Applications** or Spotlight, then enable **Show in Menu Bar** in the gear menu. Wakecup checks GitHub in the background at launch and every 24 hours while running. A blue dot on the menu bar icon signals a new release. An orange dot takes priority if sleep or brightness needs to be restored or if the selected helper needs an update. When Wakecup is idle, click **Update available** below the app name to open **About Wakecup**. Click the version there to view the release notes. While Wakecup is active, that line shows the session status. You can also check manually in **About… → Check for Updates**.

**Time remaining in menu bar** lets you choose a compact countdown (2h for 61 minutes) or a full countdown in your regional format (for example, 1:01).

**Remind me before the session ends** is off by default. Choose 5, 10, 15 or 30 minutes. Allow notifications when prompted. If notifications are already blocked, choosing an interval or **Allow notifications in macOS…** opens Wakecup’s notification settings. After granting access, select the desired interval again.

Wakecup sends a reminder when the countdown reaches the selected interval. You can extend the session by an hour from the notification. If you change the interval from 30 to 5 minutes after the first reminder, you’ll get another when 5 minutes remain. Wakecup skips reminders for unlimited sessions and timers already at or below the selected interval when you set them.

Open **Mac won’t sleep with Wakecup off?** to check the system-wide sleep setting and see which processes are requesting that macOS prevent sleep. **Check again** refreshes this list without changing any settings.

Finish the current session, then click **Download and Install…** in **About Wakecup**. Wakecup verifies the disk image, opens it in Finder, and quits. Drag the new version onto **Applications**, then double-click **Open Wakecup**. If macOS says it can’t verify the app, click **Done** if shown, then use **Open Security** to open **Privacy & Security**. For a DMG you download manually, choose **Quit Wakecup** in the gear menu before replacing the app. The steps are also in **Installation — Установка** in the image.

For updates downloaded through Wakecup 1.2.6 or later, the updated app ejects the disk image and deletes the temporary DMG when you launch it from **Applications**. If the image is in use, Wakecup tries again on the next launch. Images you download yourself are left untouched.

### CLI and MCP

The command line and MCP both control the Wakecup timer shown in the menu bar. Open Wakecup, or start it in the background with the CLI's `start` command.

```sh
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli status
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli start 3h --lid off
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli extend 30m
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli --help
```

Set a new end time at least 10 seconds ahead and within the next 30 days. For an exact time, use ISO-8601 with a time zone, for example `2030-01-01T12:00:00+05:00`. To extend or shorten the timer, specify at least 10 seconds.

The CLI returns JSON. Exit code `0` covers `completed`, `pending`, and `partiallyApplied`. A rejected command exits with `1`. If Wakecup may have received the command but the reply was lost, the outcome is `unknown` and the CLI exits with `2`. Both CLI and MCP report `unknown` in the reply. Check `status` before repeating a `pending` or `unknown` command. A `partiallyApplied` reply means some changes may already be active. Check the returned status and retry only the settings that did not change.

The status fields show the settings currently in effect. `settingsOperation` contains the progress or outcome of the latest accepted settings change, with a message when available. A new accepted change replaces that outcome, and a new session starts with no settings outcome. If the session stopped with a reason, `sessionMessage` reports it separately.

To set the thermal cutoff, use `thermal-stop critical`, `thermal-stop serious`, or `thermal-stop disabled` in the CLI, or call `wakecup_set_thermal_stop` in MCP with `thermalStopLevel`. If the first request to disable it returns `confirmation_required`, read the warning and repeat the CLI command with `--accept-thermal-risk`. In MCP, the agent shows the warning in chat and sends `acceptThermalRisk: true` after the user explicitly agrees. Wakecup saves the acknowledgement before attempting the change. A failed change can be retried without confirming again. The timer, battery cutoff, and built-in macOS protection remain active.

If status reports `needsRecovery: true`, use `restore-sleep` in the CLI or `wakecup_restore_sleep` in MCP. While recovery is in progress, the phase is `recovering`. macOS can request administrator approval for closed-lid mode or helper changes.

#### Connect Wakecup to Codex

1. Open Wakecup from **Applications** and select **MCP → Enable MCP** in the gear menu.
2. Run this command in Terminal on the same Mac.

   ```sh
   codex mcp add wakecup -- /Applications/Wakecup.app/Contents/MacOS/Wakecup --cli mcp
   ```

3. Restart Codex and ask “What’s the Wakecup status?” Keep Wakecup running while using MCP.

You can also add Wakecup directly to the Codex configuration file, `~/.codex/config.toml`.

```toml
[mcp_servers.wakecup]
command = "/Applications/Wakecup.app/Contents/MacOS/Wakecup"
args = ["--cli", "mcp"]
```

Wakecup must be running with **Enable MCP** selected for the server to start. An existing client can reconnect after a brief restart of the same Wakecup build. After updating Wakecup, reconnect the MCP server in your client to load the tools from the new build. If a command loses its reply, check status before retrying. Turning MCP off disconnects clients. After turning it back on, reconnect the client. The timer and CLI stay available.

### If your Mac does not sleep after Wakecup is off

Click **Restore Normal Sleep** if Wakecup shows that button. The troubleshooting link at the bottom of the panel opens a guide with manual steps. Wakecup normally restores the sleep setting even if the app exits unexpectedly.

If Wakecup cannot open or automatic recovery fails, quit Wakecup and any other apps that keep your Mac awake. In Terminal, run `/usr/bin/pmset -g` and look for `SleepDisabled`. If the value is `0` or the line is absent, check what is keeping the Mac awake with `/usr/bin/pmset -g assertions`.

If `SleepDisabled` remains `1` and you want to remove the system-wide sleep block, run:

```sh
sudo /usr/bin/pmset disablesleep 0
```

This clears the sleep block regardless of which app enabled it. Run `/usr/bin/pmset -g` again to confirm the result. The built app includes `RecoveryGuide.en.txt` and `RecoveryGuide.ru.txt` under `Contents/Resources`.

### Privacy and license

No analytics or external accounts. Automatic and manual update checks contact GitHub to read the latest public release. Wakecup does not require Accessibility or Input Monitoring access.

The original Wakecup source code, documentation and artwork are available under the [MIT License with the Commons Clause License Condition v1.0](LICENSE). You can use, modify and share Wakecup for free. The license prohibits selling Wakecup or a product or service whose value comes largely from it. Apple frameworks and system interface symbols remain under Apple’s terms. Wakecup bundles no third-party libraries or data.

## Русский

Wakecup не даёт Mac уснуть, пока ИИ-агент выполняет задачу. Можно задать время остановки и погасить подсветку встроенного экрана, чтобы экономить заряд.

[Скачать последнюю версию](https://github.com/makhnevvitalik/Wakecup/releases/latest)

### Возможности

- Не давать Mac уснуть 1, 3, 6 или 9 часов, до выбранного времени сегодня или в ближайшие 30 календарных дней либо до ручной остановки.
- Гасить подсветку встроенного экрана для экономии заряда, оставлять экран включённым или передавать управление macOS.
- При необходимости работать с закрытой крышкой.
- Разрешать работу от аккумулятора и останавливать Wakecup при выбранном заряде от 10% до 90%.
- Установить необязательного помощника, чтобы не вводить пароль администратора при каждом включении режима с закрытой крышкой.
- Русский и английский интерфейс, запуск при входе и проверка обновлений на GitHub.

### Установка и первый запуск

Wakecup требует **macOS 14 или новее**.

1. Скачайте универсальный DMG из [последнего релиза](https://github.com/makhnevvitalik/Wakecup/releases/latest). Он подходит для Apple Silicon и Intel.
2. Откройте DMG и перетащите **Wakecup.app** в папку **Программы**.
3. Откройте Wakecup из папки «Программы» или через Spotlight, чтобы показать его окно. Значок кружки в строке меню открывает панель с теми же настройками. При включённом автозапуске Wakecup запускается в фоне.
4. Оставьте крышку открытой, отключите **Не засыпать с закрытой крышкой**, выберите **1 час** и нажмите **Включить**. Чтобы закончить раньше, нажмите **Остановить**.

#### Первый запуск

- Можно также скачать ZIP-архив, распаковать его и перенести Wakecup в папку **Программы**.
- При первом запуске macOS может заблокировать Wakecup. Если это произошло, откройте **Системные настройки → Конфиденциальность и безопасность**, найдите сообщение о Wakecup и нажмите **Всё равно открыть**, если кнопка доступна.
- Когда Wakecup выключен, в строке меню виден контур кружки. Когда режим активен, кружка заполнена. Если на значке появилась оранжевая точка, откройте панель Wakecup, чтобы узнать причину.

### Когда остановить

- **1 час**, **3 часа**, **6 часов** и **9 часов** отсчитываются от текущего момента при запуске или во время бессрочного сеанса. Если таймер уже установлен, кнопки **+1 час**, **+3 часа**, **+6 часов** и **+9 часов** продлевают его от текущего времени окончания. После нажатия **Применить** к таймеру прибавится только выбранный интервал.
- В карточке **Время работы** выберите **Сегодня**, **Завтра** или **Выбрать дату…**, а затем введите время в поле **Остановить в**. Формат даты и времени следует региональным настройкам macOS, включая 12- или 24-часовой режим. Можно набрать `0930`, чтобы получить 9:30. В 12-часовом режиме также выберите время до или после полудня. Если время уже прошло, кнопка **Завтра** перенесёт его на следующий день.
- **∞** или **Бессрочно** оставляет Wakecup включённым до ручной остановки или пока это позволяют настройки питания.

Пока Wakecup активен, изменения времени, питания, режима крышки или подсветки вступают в силу после нажатия **Применить** под шапкой. **Отменить** сбрасывает правки. Чтобы изменить режим крышки, сначала откройте её. Если вы не меняли таймер, время окончания сохранится, даже если macOS запросит разрешение администратора.

По умолчанию Wakecup завершает сеанс, когда macOS сообщает о критическом нагреве. Чтобы остановиться раньше, на основной панели в строке **Остановить при нагреве** выберите **Высоком**. Этот порог срабатывает при высоком и критическом нагреве. Wakecup восстанавливает подсветку, возвращает управление сном macOS и показывает причину остановки. После охлаждения запустите новый сеанс вручную. Пункт **Не останавливать** отключает автоматическую остановку Wakecup после подтверждения предупреждения. Встроенная защита Mac продолжает работать. Во время сеанса новый порог вступает в силу после нажатия **Применить**. Если при подтверждении отметить **Больше не показывать**, Wakecup запомнит согласие сразу.

### Подсветка экрана

Простой пример. Пока ИИ-агент выполняет задачу, оставьте крышку открытой и отключите **Не засыпать с закрытой крышкой**. Выберите **3 часа** и **Без подсветки**. Если Wakecup предложит, настройте сочетание для переключения подсветки. Если Mac работает от аккумулятора, включите **Не засыпать без зарядки** и задайте порог остановки ниже текущего заряда. Нажмите **Включить**.

| Режим | Что происходит |
| --- | --- |
| **Как в настройках macOS** | Экран может погаснуть по системному таймеру, а Mac продолжит работать. |
| **Не выключать** | Экран остаётся включённым, пока работает Wakecup. |
| **Без подсветки** | Через 10 секунд яркость поддерживаемого встроенного экрана падает до нуля, а сам экран остаётся включённым. |

При первом выборе **Без подсветки** Wakecup предложит настроить сочетание **Переключение подсветки**. В редакторе можно выбрать букву или цифру с Control, Option или Command, либо F1–F20 с одним или несколькими модификаторами Shift, Control, Option или Command. Буквы и цифры привязаны к физическим клавишам и подписаны по американской раскладке. Пока подсветка включена, сочетание можно изменить в строке **Переключение подсветки** на основной панели. Если сочетание уже занято macOS, редактор предложит выбрать другое. Если сочетание может заменить распространённую команду, например копирование, или перехватить ввод текста в одной из раскладок, включённых в macOS, редактор попросит подтвердить назначение. Предупреждение показывает текущую раскладку, если сочетание влияет на ввод в ней, или другую включённую раскладку.

Во время сеанса Wakecup сочетание срабатывает из любого приложения и сразу гасит подсветку, даже если идёт отсчёт. Следующее нажатие вернёт прежнюю яркость и режим экрана. Таймер продолжит идти. Если изменить яркость системными средствами, Wakecup вернёт предыдущий режим экрана и сохранит выбранную яркость. Если остановить или закрыть Wakecup при погашенной подсветке, приложение вернёт сохранённую яркость. Если подсветка уже включена, Wakecup оставит выбранный уровень. При неожиданном завершении приложения подсветку может восстановить отдельный процесс. Настройки блокировки экрана macOS Wakecup оставляет прежними.

### Аккумулятор и закрытая крышка

**Не засыпать без зарядки** разрешает работу от аккумулятора. Если настройка выключена, для включения нужна зарядка; при её отключении Wakecup остановится. Если работа от аккумулятора разрешена, выбранный порог остановки действует при питании от аккумулятора, в том числе с закрытой крышкой. При подключённой зарядке этот порог не применяется.

Чтобы работать с закрытой крышкой, при открытой крышке включите **Не засыпать с закрытой крышкой**, нажмите **Включить** и подтвердите запрос macOS, если он появится. Закрывайте крышку, когда Wakecup покажет, что режим активен. Разрешение администратора нужно для временного изменения системной настройки сна.

Если пользуетесь этим режимом часто, остановите Wakecup, нажмите **Установить** в строке **Помощник** и подтвердите запрос macOS. Помощник получает права при установке и не хранит пароль. Управлять им можно через **Настроить…** в той же строке. Установка, обновление и удаление по-прежнему требуют разрешения администратора.

После обновления Wakecup нажмите **Обновить** в строке **Помощник**, если приложение предложит это сделать. Новая версия помощника уже входит в приложение. Через **Настроить…** можно вернуть запрос пароля или удалить помощника. Перед обновлением или удалением приложения или помощника остановите Wakecup.

При работе с закрытой крышкой оставляйте вентиляцию открытой. Wakecup просит macOS не засыпать, но не гарантирует продолжение задач при выключении компьютера или других принудительных остановках системы.

### Настройки и обновления

В меню шестерёнки можно выбрать **Язык**, включить **Запускать при входе**, настроить значок и остаток времени в строке меню. Пункт **Показывать в строке меню** включён по умолчанию. Чтобы вернуть скрытый значок, откройте Wakecup из папки **«Программы»** или через Spotlight, затем включите **Показывать в строке меню** в меню шестерёнки. Wakecup проверяет GitHub в фоне при запуске и каждые 24 часа, пока приложение запущено. Синяя точка на значке в строке меню сообщает о новом релизе. Оранжевая точка имеет приоритет, если нужно восстановить сон или яркость либо обновить выбранного помощника. Если вышла новая версия, нажмите **Доступно обновление** под названием, чтобы открыть окно **О приложении Wakecup**. Описание релиза открывается по ссылке с номером версии в этом окне. Пока Wakecup активен, на этой строке виден статус работы. Проверить обновления вручную можно через **О приложении… → Проверить обновления**.

В пункте **Остаток времени в строке меню** можно выбрать краткий формат с округлением вверх (2ч для 61 минуты) или полный формат с учётом региональных настроек macOS (например, 1:01).

**Напомнить до конца сеанса** по умолчанию выключено. Выберите 5, 10, 15 или 30 минут. При первом включении разрешите уведомления в macOS. Если уведомления уже запрещены, выбор интервала или пункта **Разрешить уведомления в macOS…** откроет системные настройки уведомлений Wakecup. После выдачи разрешения выберите нужный интервал ещё раз.

Напоминание приходит, когда до конца сеанса остаётся выбранное время. Из уведомления можно продлить сеанс на час. Если после напоминания за 30 минут выбрать 5 минут, Wakecup напомнит ещё раз за 5 минут до конца сеанса. Если при настройке осталось столько же времени или меньше, напоминания не будет. Для сеансов без таймера напоминания отключены.

В справке **«Wakecup выключен, а Mac не засыпает?»** видны состояние общего запрета сна и процессы, которые запрашивают запрет сна у macOS. Кнопка **«Проверить ещё раз»** обновляет данные. Проверка не меняет настройки.

Завершите сеанс и нажмите **«Скачать и установить…»** в окне **«О приложении Wakecup»**. Wakecup проверит образ, откроет его в Finder и завершит работу. Перетащите новую версию на **«Applications»** и дважды нажмите **«Open Wakecup»**. Если macOS сообщает, что не может проверить приложение, нажмите **«Готово»**, если эта кнопка есть. Ярлык **«Open Security»** откроет **«Конфиденциальность и безопасность»**. Если скачали DMG вручную и Wakecup ещё запущен, перед заменой выберите **«Завершить Wakecup»** в меню с шестерёнкой. Шаги установки также описаны в файле **«Installation — Установка»** в образе.

Если вы скачали обновление через Wakecup 1.2.6 или новее, при запуске новой версии из папки **«Программы»** приложение извлечёт образ и удалит временный DMG-файл. Если образ занят, Wakecup повторит попытку при следующем запуске. Образы, которые вы скачали самостоятельно, останутся без изменений.

### CLI и MCP

CLI и MCP управляют тем же таймером, что и панель Wakecup. Откройте приложение или запустите его в фоне командой CLI `start`.

```sh
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli status
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli start 3h --lid off
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli extend 30m
/Applications/Wakecup.app/Contents/MacOS/Wakecup --cli --help
```

Выберите время остановки в пределах ближайших 30 дней. До него должно оставаться не меньше 10 секунд. Точное время укажите в формате ISO-8601 с часовым поясом, например `2030-01-01T12:00:00+05:00`. Продлить или сократить таймер можно минимум на 10 секунд.

CLI возвращает результат в JSON. Код выхода `0` соответствует результатам `completed`, `pending` и `partiallyApplied`. Отклонённая команда возвращает код `1`. Если Wakecup мог получить команду, но ответ потерялся, результат будет `unknown`, а код выхода CLI — `2`. Результат `unknown` возвращают и CLI, и MCP. Перед повтором команды с результатом `pending` или `unknown` проверьте `status`. При ответе `partiallyApplied` часть изменений могла уже вступить в силу. Сверьте значения в статусе и повторите только те изменения, которые не применились.

Поля статуса показывают действующие настройки. В `settingsOperation` видны ход или итог последнего принятого изменения настроек и пояснение, если оно есть. Следующее принятое изменение заменяет этот итог, а новый сеанс начинается без него. Если сеанс завершился с указанием причины, она доступна отдельно в `sessionMessage`.

Если в статусе указано `needsRecovery: true`, выполните `restore-sleep` в CLI или `wakecup_restore_sleep` в MCP. Во время восстановления статус показывает фазу `recovering`. Для работы с закрытой крышкой и управления помощником macOS может запросить разрешение администратора.

#### Подключение к Codex

1. Откройте Wakecup из папки «Программы» и выберите **MCP → Включить MCP** в меню шестерёнки.
2. Выполните команду в Терминале на том же Mac.

   ```sh
   codex mcp add wakecup -- /Applications/Wakecup.app/Contents/MacOS/Wakecup --cli mcp
   ```

3. Перезапустите Codex и спросите «Какой сейчас статус Wakecup?». Для работы MCP оставьте Wakecup запущенным.

Если удобнее настроить подключение вручную, добавьте [блок конфигурации](#connect-wakecup-to-codex) в файл `~/.codex/config.toml`.

Сервер запускается, когда Wakecup открыт и MCP включён. После короткого перезапуска той же сборки Wakecup существующее подключение восстанавливается. После обновления Wakecup заново подключите MCP-сервер в клиенте, чтобы загрузить инструменты новой сборки. Если ответ на команду потерялся, проверьте статус перед повтором. Если выключить MCP в меню, подключение закроется. После повторного включения подключите клиент снова. Таймер и CLI останутся доступны.

### Если Wakecup выключен, а Mac не засыпает

Если Wakecup показывает кнопку **Восстановить обычный сон**, нажмите её. Ссылка внизу панели открывает инструкцию по ручному восстановлению. Wakecup обычно восстанавливает сон даже при неожиданном завершении приложения.

Если Wakecup не открывается или автоматическое восстановление не помогло, завершите Wakecup и другие приложения, которые удерживают Mac от сна. В Терминале выполните `/usr/bin/pmset -g` и найдите `SleepDisabled`. Если значение равно `0` или такой строки нет, посмотрите, что мешает сну, с помощью `/usr/bin/pmset -g assertions`.

Если `SleepDisabled` остаётся равным `1` и вы хотите снять общий запрет сна, выполните:

```sh
sudo /usr/bin/pmset disablesleep 0
```

Команда снимает запрет сна, даже если его включила другая программа. Повторите `/usr/bin/pmset -g`, чтобы проверить результат. Текстовые инструкции `RecoveryGuide.ru.txt` и `RecoveryGuide.en.txt` лежат внутри приложения в `Contents/Resources`.

### Приватность и лицензия

Аналитики и внешних аккаунтов нет. При автоматической и ручной проверке обновлений приложение обращается к GitHub за последним публичным релизом. Доступ к Универсальному доступу и Мониторингу ввода не требуется.

Исходный код, документация и оригинальная графика Wakecup доступны по [лицензии MIT с условием Commons Clause License Condition v1.0](LICENSE). Wakecup можно использовать, изменять и распространять бесплатно. Лицензия запрещает продавать Wakecup, а также продукты и услуги, ценность которых в значительной степени основана на нём. На системные компоненты и символы интерфейса распространяются условия Apple. В Wakecup нет сторонних библиотек и наборов данных.
