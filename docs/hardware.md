# Hardware: Waveshare ESP32-P4-Knob-Touch-AMOLED-1.75

Sources:
- the [Waveshare wiki](https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X);
- `knob_board.h` in the Waveshare submodule;
- the tests done on the board (ESP32-P4 rev v3.2, 32 MB flash).

## Components

| Function | Component | Connection |
|---|---|---|
| SoC | ESP32-P4 (ESP32-P4NRW32X), rev v3.2, 32 MB flash, PSRAM | — |
| 2.4 GHz Wi-Fi and Bluetooth | ESP32 coprocessor | SDIO (`esp-extconn` component). The P4 loads its firmware into RAM at every startup. |
| Display | 1.75" AMOLED, 466×466, CO5300 driver | 1-lane MIPI-DSI, reset on GPIO29 |
| Touch | CST9217 | I2C 0x5A, INT GPIO26, RST GPIO27 |
| Knob | two direction switches | CW GPIO20, CCW GPIO21, active low, one pulse per detent |
| Vibration | motor with DRV8837 driver | IN1 GPIO22, IN2 GPIO23 (IN1=1 and IN2=0 turn it on) |
| BOOT button | in a pinhole in the case: press it with a paper clip | GPIO35, active low |
| PWR button | the only one that can be reached with the case closed; through a BSS138 transistor that inverts the signal | GPIO2, HIGH when pressed; also connected to PWRON of the AXP2101 |
| Audio playback | ES8389 codec + NS4150B amplifier | I2C 0x10. I2S: MCLK 13, BCLK 12, WS 10, DOUT 9. PA_EN on GPIO53. |
| Microphones (not used) | ES7210, two microphones | I2C 0x40, I2S DIN 11 |
| Power management | AXP2101 | I2C 0x34 |
| Clock | PCF85063A | I2C 0x51 |
| IMU | QMI8658, 6 axes | I2C 0x6B (or 0x6A) |
| microSD | 4-bit SDMMC | CLK 43, CMD 44, D0-D3 39-42 |
| Battery (optional) | 3.7 V 800 mAh | PH1.25 connector |

The I2C bus is shared: SDA GPIO7, SCL GPIO8.

## Things to remember

- **Knob:**
  - it is not a quadrature encoder: each detent produces a pulse on the pin for its direction;
  - debounce at 1 kHz with 2 samples (`firmware/main/knob_input.c`);
  - according to the documentation, it doesn't appear to be pressable.
- **Vibration:** with pulses under about 40 ms it can hardly be felt, and it gets confused with the mechanical click of the knob. When holding the knob in your hand, 45 ms is too little and 60 is fine.
- **The motor must be braked:** if you only cut the current, it keeps spinning for a couple of tenths of a second. With detents close together, the small taps merge into a buzz that seems unrelated to the knob. `knob_input.c` brakes it (IN1 and IN2 high) after every pulse, like the factory firmware.
- **Vibration disturbs the system timer:** while the motor is spinning, the SYSTIMER can jump back by seconds. The FreeRTOS tick stops and the board restarts with `Interrupt wdt timeout`, with both cores stuck waiting. This is documented by the factory firmware (`haptic_service.c`), which is where the protection in `firmware/main/haptic_guard.c` comes from. The motor must be turned on only with `knob_haptic_play()`, which activates the protection by itself.
- **PWR turns the board off if it stays pressed for 6 seconds.** The pin also goes to PWRON of the AXP2101, which decides on its own, without the firmware. Values read on the board (meaning from the datasheet, section 6.13.2):

  | Register | Value | Meaning |
  |---|---|---|
  | `0x22` | `0x06` | power-off from PWRON enabled, and it powers off instead of restarting |
  | `0x27` | `0x14` | powers off after 6 s (`OFFLEVEL` field: it can only be 4, 6, 8 or 10 s); it turns back on with a 128 ms press |
  | `0x10` | `0x34` | a 16 s press cuts the power completely |

  The firmware uses presses of up to 1.5 s and doesn't write to these registers. Waveshare's `02_buttons` example treats PWR as active low, but at rest the pin is low and when pressed it is high.
- **IMU axes:** the QMI8658 is mounted rotated by half a turn around the vertical axis of the screen: with the screen facing up it reads **−1 g** on Z. This comes from the factory firmware (`imu_service.c`), which measured it. `firmware/main/imu.c` converts to the axes of the screen, where Z is +1 at rest on the table.
- **Speaker volume:** from 1 to 100 the driver goes from −49.5 to 0 dB, half a decibel per unit, then adds 3.6 for the difference between the codec's 3.3 V and the 5 V it assumes for the amplifier. At volume 100 a sample above about 21,600 (out of 32,767) distorts: `firmware/main/sound.c` stops at 21,000.
- **USB-C:** the orientation of the plug selects between the CH343P serial port (for flashing and reading the logs; on macOS it appears as `/dev/cu.usbmodem…`) and the P4's native USB. If the serial port doesn't appear, turn the plug over at the board end.
- **Flashing mode:** if the board doesn't enter it by itself, hold BOOT down with a paper clip, power off and on again, then release.
- **Opening the serial port restarts the board:** on macOS this happens even when keeping DTR and RTS at rest (in the log, `rst:0x1 (POWERON)`). To observe a reconnection, open the port before starting the test.
- **Joining Wi-Fi with ESP-IDF 6:** the published version of `esp-extconn` (0.3.3) sees the networks but can't join them, and every attempt ends with reason 2 (`AUTH_EXPIRE`). For this reason the firmware uses the corrected copy that Waveshare keeps in `examples/factory/components/esp-extconn` (see `firmware/CMakeLists.txt`). Whether 0.4.0 fixes the problem has not been tested.
- **Wi-Fi:** 2.4 GHz only. It receives much worse than a computer in the same spot (−80/−90 dBm where the Mac measures −53/−69), so it needs a nearby access point: the firmware scans all the channels and chooses the strongest. Internal antenna; an external one (IPEX) requires moving a resistor.
- **Useful Waveshare examples** (`vendor/.../examples/esp-idf/`):

  | Example | Topic |
  |---|---|
  | `03_wifi` | Wi-Fi through `knob_wireless` |
  | `10_qmi8658` | IMU |
  | `09_rtc` | clock |
  | `05_axp2101` | power management and battery |
  | `13_speaker_output` | speaker |
  | `16_a2dp_sink` | audio, coprocessor and knob together |
  | `11_display_touch` | display and touch |

- **Examples 10 and 11:** they use `vTaskDelay(pdMS_TO_TICKS(5))` with the tick at 100 Hz, and the task watchdog triggers every 5 s. agent-knob uses the tick at 1000 Hz.

## Restoring the factory firmware

This operation erases the saved settings.

```bash
source ./env.sh
python -m esptool --chip esp32p4 -p "$ESPPORT" --baud 921600 write-flash --flash-mode dio --flash-freq 80m --flash-size 32MB 0x0 vendor/ESP32-P4-Knob-Touch-AMOLED-1.75/firmware/ESP32-P4-Knob-Touch-AMOLED-1.75_FactoryOnly_20261103.bin
```

## Documentation and datasheets

| Resource | Link |
|---|---|
| Product wiki | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X |
| Use with ESP-IDF | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/ESP-IDF |
| Use with Arduino | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/Arduino |
| Flashing and erasing the firmware | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/Firmware-Flashing |
| Factory firmware (use) | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/Instructions-For-Use |
| FAQ | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/FAQ |
| Resources and datasheets | https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X/Resources-And-Documents |
| Official examples (GitHub) | https://github.com/waveshareteam/ESP32-P4-Knob-Touch-AMOLED-1.75 |
| Board definition for the board manager | https://components.espressif.com/components/waveshare/waveshare_boards |
| Product video | https://www.youtube.com/watch?v=0SnLWyLnp-M |

| Component | Role | Datasheet |
|---|---|---|
| ESP32-P4 | main processor | [datasheet](https://documentation.espressif.com/esp32-p4_datasheet_en.pdf), [technical reference manual](https://documentation.espressif.com/esp32-p4_technical_reference_manual_en.pdf) |
| ESP32 | Wi-Fi and Bluetooth coprocessor | [datasheet](https://documentation.espressif.com/esp32_datasheet_en.pdf) |
| CO5300 | AMOLED display driver | [datasheet](https://files.waveshare.com/wiki/common/Co5300_Datasheet.pdf) |
| ES8389 | audio codec (playback) | [datasheet](https://files.waveshare.com/wiki/common/ES8389_DS.pdf) |
| ES7210 | microphone ADC | [datasheet](https://files.waveshare.com/wiki/common/ES7210-datasheet.pdf) |
| AXP2101 | power management | [datasheet](https://files.waveshare.com/wiki/common/X-power-AXP2101_SWcharge_V1.0.pdf) |
| PCF85063A | clock (RTC) | [datasheet](https://files.waveshare.com/wiki/common/PCF85063A.pdf) |
| QMI8658 | 6-axis IMU | [datasheet](https://files.waveshare.com/wiki/common/QMI8658C.pdf) |

Waveshare doesn't publish the datasheets of the CST9217 (touch), DRV8837 (motor) and NS4150B (amplifier). The resources don't include the schematic or the mechanical files either.
