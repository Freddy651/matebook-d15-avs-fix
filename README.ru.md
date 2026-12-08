# Звук Huawei MateBook D 15 2022 в Linux

[English](README.md)

Фикс включает встроенный цифровой микрофон и сохраняет аналоговый вывод
звука на Huawei MateBook D 15 2022 с Intel Tiger Lake. Скрипт предназначен
для Arch Linux и Omarchy с systemd и mkinitcpio.

| Компонент | Поддерживаемый вариант |
| --- | --- |
| DMI-модель | `BoDE-WXX9` |
| Плата | `BoDE-WXX9-PCB-B3` или `BoDE-WXX9-PCB-B4` |
| Аудиоконтроллер / подсистема | `8086:a0c8` / `152d:1371` |
| Аналоговый кодек | Conexant SN6140 (`14f1:1f87`) |

На B4 с ядром `7.3.6-15-omarchy` и прежней конфигурацией ядро распознаёт
драйвер AVS и карты DMIC и HDAudio. Для B3 тот же способ описан отдельно.
Запись и воспроизведение после холодного старта с новой версией установщика
ещё предстоит проверить. Вариант `BOD-WXX9` требует отдельной диагностики.
[Разбор проблемы и способа исправления](https://akiralyu.com/en/posts/linux-matebook-sound-fix/)

## Установка

Проверьте модель командой `./matebook-avs-fix.sh --status`.
В запущенном ядре должен быть модуль `snd_soc_avs`. Установите зависимости:

```bash
sudo pacman -S --needed 7zip alsa-utils linux-firmware-intel
```

Скачайте `HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip` для модели
2022 года с Intel. Для распаковки понадобится около 500 МБ в `/tmp`.
[Загрузка драйверов Huawei](https://consumer.huawei.com/ru/support/laptops/matebook-d-15-2022/)

Распакуйте прошивку от обычного пользователя. В команду установки
подставьте путь, который напечатает первая команда после проверки SHA-256.

```bash
./matebook-avs-fix.sh --prepare-only ~/Downloads/HUAWEI_Matebook_D_15_2022_ISST_10.29.0.6367.zip
sudo ./matebook-avs-fix.sh --install '/tmp/matebook-avs.XXXXXXXX/payload/IntelSST/Fw/dsp_fw_release.bin'
```

Если та же прошивка уже установлена, достаточно
`sudo ./matebook-avs-fix.sh --install`. Если раньше меняли драйвер звука
через modprobe или параметры загрузки ядра, сохраните и уберите
конфликтующую настройку перед установкой. После установки сохраните
работу, выполните `sudo poweroff` и включите ноутбук кнопкой.

## Проверка и откат

В выводе `./matebook-avs-fix.sh --status` проверьте `snd_soc_avs`, `DMIC`
и `HDAudio`. Проверьте звук отдельно через динамики и наушники.
Выберите встроенный микрофон в настройках звука и сделайте короткую
запись. Для прямой проверки ALSA:

```bash
recording=$(mktemp --suffix=.wav)
arecord -D plughw:CARD=DMIC,DEV=0 -f S32_LE -r 48000 -c 2 -d 5 "$recording"
aplay "$recording"
rm -- "$recording"
```

Если ALSA сообщает, что устройство занято, запишите через приложение
рабочего стола. При наличии карты DMIC без сигнала проверьте
`amixer -c DMIC sget DMIC` и `systemctl status matebook-d15-dmic.service`.
Сервис выставляет усиление DMIC на 100% при появлении карты.

```bash
sudo ./matebook-avs-fix.sh --revert
sudo poweroff
```

Откат удаляет файлы, созданные этой версией установщика, и пересобирает
initramfs. Если файл после установки редактировали, скрипт остановится
перед удалением. Старые `huawei-audio.conf`, `avs-dmic-volume.service` и
личный конфиг WirePlumber управляются отдельно. Если прежняя конфигурация
работает, её можно оставить. Перед переходом проверьте прежние параметры
и отключите старый сервис громкости, если он включён.

Код и документация распространяются по [лицензии MIT](LICENSE).
Прошивку Intel нужно получить отдельно из пакета Huawei.
