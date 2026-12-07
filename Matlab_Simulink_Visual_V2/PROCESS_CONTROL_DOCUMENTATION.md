# MIXR-1 Process-Control Mode (Mode 3): Documentation

Level control of the MIXR-1 apparatus from MATLAB/Simulink, running on the Raspberry Pi 4B.
Covers the model, the hardware interface, the calibration, the changes made, and the open items.
Last updated 2026-12-07. All paths are inside `Matlab_Simulink_Visual_V2/` unless stated.

---

## 1. What this mode does

A student sets a target water level and a band. A Simulink controller switches a pump (inflow) and a
normally-closed solenoid valve (drain) so that the level cycles around the target. The level is measured
by a VL53L4CD time-of-flight (ToF) sensor. The model is built on the PC, cross-compiled, copied to the Pi
and run in **external mode (Monitor & Tune)** at **20 Hz** (fixed step 0.05 s, stop time infinite). The
student changes the setpoint, band and pump flow live from Dashboard blocks, with no rebuild.

The control law is **on/off with hysteresis**: a device switches on at the lower threshold and off at the
upper threshold, and keeps its state in between. The loop does not settle at the target; it sustains a limit
cycle whose period and amplitude follow from the band width and the process dynamics.

## 2. Architecture and signal path

```
 Dashboard (mode, setpoint, band, pump flow)
        |
        v
 Level Sensor ----> Controller ----> Pump Guard ----+
 (tof_read +        (student-facing)  Valve Guard ---+--> Actuators ----> act2_wrapper.c ----> VNH5019 ----> pump, valve
  level_calc)            ^                                  (volts->PWM)                          (GPIO/PWM)
        |                |
        +--- level, valid -----------------------------------+ (guards also read level and valid)
```

| Block | File | Job |
|---|---|---|
| Level Sensor (read) | `ls_tof_read_block.m` | Reads the VL53L4CD. Real frames on the Pi, simulated frames in PC simulation. |
| Level Sensor (maths) | `ls_level_calc_block.m` | Distance to level, 3-sample median, validity flag. |
| Controller | `mode_controller_block.m` | Mode logic and hysteresis switching. Clamps the pump and valve volts. |
| Pump Guard | `pump_guard_block.m` | Forces the pump off at the ceiling, with no valid level, or after the run limit. |
| Valve Guard | `valve_guard_block.m` | Forces the valve closed at the floor, with no valid level, or after the run limit. |
| Actuators | `hw_actuators_block.m` | Turns approved volts into PWM counts and calls the C driver. |

The Controller has no access to the actuator pins. The only route to the hardware is through the guards.

### C sources (compiled with the model)

| File | Job |
|---|---|
| `platform.c` / `platform.h` | I2C layer for the VL53L4CD on **`/dev/i2c-1`**, sensor address `0x29`. Implements the register reads and writes the ST driver expects. |
| `VL53L4CD_api.c` / `.h` | ST sensor driver (not edited). |
| `tof_wrapper.c` / `.h` | Starts the sensor and delivers frames to the model. |
| `act2_wrapper.c` / `.h` | Pump and valve pin driver. Hard count limits, parks both outputs on exit. |

## 3. Hardware

### Driver channels (GPIO, BCM numbering)

| Function | Pump (channel M1) | Valve (channel M2) |
|---|---|---|
| Direction A (INA) | 17 | 5 |
| Direction B (INB) | 27 | 6 |
| PWM | 13 (hardware PWM1) | 12 (hardware PWM0) |
| Enable (EN) | 18 | 14 |

Both channels have an independent enable. The valve enable (GPIO 14) was added after an earlier build left
that channel permanently disabled. `act2_wrapper.c` sets all of these pins low on start-up, on normal exit
and on a stop request or crash. SIGKILL cannot be caught.

### Actuators

| | Pump | Solenoid valve |
|---|---|---|
| Type | DC centrifugal | Normally closed, brass |
| Rating | 6 to 12 V, 1100 L/h at 12 V | 6 to 12 V, on/off |
| Supply | 24 V | 24 V |
| Drive | PWM duty set by the pump volts (section 7) | Fixed at 192 counts when on |

The driver is a Pololu dual VNH5019. The supply is 24 V and both actuators are rated 12 V, so they are
driven by PWM. PWM counts are out of 1024.

### Level sensor

VL53L4CD on I2C bus 1, address `0x29`, 200 ms timing budget (one new range every 0.2 s), offset -26 mm.
The sensor looks at a styrofoam floater on the water surface.

## 4. Codes and states

### Controller `status`

| Code | Meaning |
|---|---|
| 0 | Off (mode 0) |
| 1 | Raising the level (the pump is the device doing the work) |
| 2 | Lowering the level (the valve is the device doing the work) |
| 3 | No valid level (a mode is selected but the sensor reading is not trusted) |
| 4 | Waiting for mode 0 after start-up (start-up lockout) |

### Modes

| Mode | Behavior |
|---|---|
| 0 | Everything off. |
| 1 (HysteresisA) | Pump always on at the pump volts. The valve switches: opens above setpoint + band, closes below setpoint - band. |
| 2 (HysteresisB) | Valve always open. The pump switches: on below setpoint - band, off above setpoint + band. |
| 3 (Drain) | Instructor drain. Valve open, pump off. The Valve Guard closes the valve at the 2 mm floor. |

**Start-up lockout:** on the Pi, nothing runs until the mode has been 0 at least once since the program
started. A model that starts with mode 1 or 2 left on cannot actuate by itself.

### Guard codes

| Code | Meaning | Pump guard | Valve guard |
|---|---|---|---|
| 0 | OK | yes | yes |
| 1 | No valid level | yes | yes |
| 3 | Level at the ceiling (pump held off) | yes | no |
| 4 | Continuous-run limit reached | yes | yes |
| 5 | Level at the floor (valve held closed) | no | yes |

The pump resumes only 5 mm below the trip level. The valve reopens only 2 mm above the floor. The run limit
is cleared after 2 s of being commanded off.

### Sensor `valid`

True only if a good frame (sensor status 0, corrected distance 30 to 2000 mm) arrived within the last
12 steps (0.6 s). Bad or missing frames never refresh it. When false, the controller reports status 3 and
both guards report code 1.

## 5. The bench file `bench_mixr1.json`

One file holds this bench's numbers. `load_bench.m` checks it and puts it in the workspace as
`mixr1_bench`. It is inlined at build time, so **a change needs `load_bench` (or `mixr1_setup`) then a
rebuild and redeploy**.

| Key | Current | Meaning |
|---|---|---|
| `tof_offset_mm` | -26 | Offset applied in the sensor driver |
| `tof_budget_ms` | 200 | Timing budget (10 to 200 allowed) |
| `tof_gain`, `tof_intercept` | 1.00901, 14.477 | Calibration line: measured = gain x true + intercept |
| `zero_mm` | 389 | Sensor-to-empty-tank distance |
| `thickness_mm` | 1 | Floater thickness |
| `lgain` | 1.0 | Final level scale factor |
| `max_level_mm` | 300 | Maximum level |
| `ceiling_margin_mm` | 40 | Pump trips at max_level - margin (260 mm) |
| `valve_floor_mm` | 2 | Valve closes at this level |
| `min_V`, `max_V` | 1, 12 | Pump and valve volts clamp |
| `min_band_mm` | 2 | Smallest allowed band |
| `max_run_s` | 1800 | Continuous-run limit (placeholder value) |
| `pump_on_counts` | 167 | Maximum pump PWM counts |
| `valve_on_counts` | 192 | Valve PWM counts when on |
| `pump_flow_max_Lph` | 663.1 | Measured pump flow at 12 V (no sensor) |
| `pump_flow_ref_V` | 12 | Volts at which that flow applies |

## 6. Student interface (Dashboard)

`mixr1_setup.m` creates tunable parameters (exported globals) that Dashboard blocks are bound to.

| Parameter | Default | Range | Control |
|---|---|---|---|
| `student_mode` | 0 | 0 off, 1, 2, 3 | Rotary switch: Off, HysteresisA, HysteresisB, Drain |
| `student_sp` | 100 mm | 50 to 250 | Slider + Edit |
| `student_band` | 5 % | 5 to 10 | Slider + Edit |
| `student_pumpFlow` | 500 L/h | about 330 to 660 | Slider + Edit |
| `student_pumpV` | 9 V | 6 to 12 | Old volts knob. Unused once the pump is on flow. |

Also created by setup: `mixr1_V_per_Lph` (12 / 663.1) and `mixr1_Lph_per_V` (663.1 / 12).

**Typed values.** A Dashboard Edit block bound to the same parameter as a slider stays in sync with it.
Typed values can go outside the slider range, but the Controller still clamps them: the setpoint to stay
below the pump trip level, the band to 0 to 50 %, and the pump volts to `min_V`..`max_V`.

**Rewiring to flow** (done in Simulink by hand):
1. The pump's source Constant becomes `student_pumpFlow`.
2. Add a Gain block with value `mixr1_V_per_Lph` between it and the Controller's `pumpV` input.
3. Slider range 330 to 660 L/h, with a matching Edit block.
4. Optional readout: the pump guard's applied volts through a Gain of `mixr1_Lph_per_V`.

## 7. Pump drive: volts, counts and flow

### Why this exists

Originally the model sent fixed PWM counts from the bench file and used the volts only as on/off, so changing
`pumpV` did nothing at the driver. `hw_actuators_block.m` now maps the pump volts to counts. The valve is
still fixed at 192 counts, because an on/off valve's flow does not depend on voltage.

### Volts to counts (measured with a multimeter at the pump terminals, 24 V supply)

| Set (counts = 149 x s / 12) | Counts | Meter volts |
|---|---|---|
| 1 | 12 | 1.92 |
| 2 | 25 | 3.2 |
| 3 | 37 | 4.1 |
| 4 | 50 | 4.9 |
| 5 | 62 | 5.7 |
| 6 | 75 | 6.5 |
| 7 | 87 | 7.2 |
| 8 | 99 | 7.9 |
| 9 | 112 | 8.7 |
| 10 | 124 | 9.4 |
| 11 | 137 | 10.2 |
| 12 | 149 | 10.9 |
| (extrapolated) | 167 | 12.0 |

`hw_actuators_block.m` interpolates between these points, so **`pumpV` means the multimeter volts at the
pump**. The 167-count point is extrapolated from the trend and has not been measured. The set-versus-measured
gap is expected: the driver outputs PWM, a multimeter averages it poorly, and the motor's back-EMF raises the
average above duty x supply. An oscilloscope has not been used to characterise the duty-to-voltage relation.

### Volts to flow

Pump flow is taken as proportional to the volts, anchored at the measured free flow at 12 V.

Source (other study, no sensor in line, L/h): 667.3, 663.7, 661.0, 663.2, 660.2, average **663.1**.
With a YF-S201 flow sensor in line: average 572.7 (13.6 % flow loss).

`Q (L/h) = 663.1 x V / 12 = 55.26 x V`

| Volts | Flow (L/h) | Flow (mL/s) | Basis |
|---|---|---|---|
| 12 | 663.1 | 184.2 | Measured |
| 11 | 607.8 | 168.8 | Linear |
| 10 | 552.6 | 153.5 | Linear |
| 9 | 497.3 | 138.1 | Linear |
| 8 | 442.1 | 122.8 | Linear |
| 7 | 386.9 | 107.5 | Linear |
| 6 | 331.6 | 92.1 | Linear (lower limit of the other study's observation) |
| below 6 | | | Extrapolated, no support |

Caveats: this is a free-flow value. In the tank, with piping and rising water, the delivered flow is lower.
The one-point model should be confirmed with a bucket-and-timer measurement at 6 V or 9 V.

## 8. Running the model (V2)

1. Pi side (from `1_STARTUP_STEPS.txt`): `ls /dev/i2c-1` must exist, and `i2cdetect -y 1` must show `29`.
2. In MATLAB, in this folder: run `mixr1_setup`. This loads the bench file and creates the student parameters.
3. Open the model `mixr1_v2_dev`. Solver fixed-step 0.05 s, Stop Time `inf`.
4. Hardware tab, Monitor & Tune. The build takes a few minutes.
5. Set the mode to **0 first** (start-up lockout), then to 1 or 2.
6. Check the displays: `valid` true, status as expected, level near 0 on an empty tank.

`1_STARTUP_STEPS.txt` was written for the v1 model: its `init_params`, `fc` and `fc_preset` steps are
replaced by `mixr1_setup` and the Dashboard.

## 9. Testing and validation

### Logic tests (no hardware)

- `test_mode_controller.m`: switching logic and limits on a fake tank.
- `test_guards.m`: both guards, including bypass attempts, plus the controller and guards together.

### Measured results (from the manuscript, Chapter 6)

| Item | Result |
|---|---|
| Level vs steel ruler, Simulink build, 25 fills | mean +1.56 mm, mean absolute 1.80 mm, RMS 2.23 mm |
| Same, C++ backend | read 2.7 to 5.2 mm high, mean 3.3 mm |
| Range update interval | 0.198 s mean |
| Valve drain flow | about 270 to 300 L/h, same at 6 V and 12 V |
| Hysteresis test, 20 mm band | period 23.8 s, 2.5 pump on-off pairs/min, peak-to-peak about 26 mm |
| Hysteresis test, 50 mm band | period 47.1 s, 1.3 pairs/min, peak-to-peak about 55 mm |
| Response delay at the lower threshold | 1.4 to 2.4 s |

Level calibration: the correction is `d' = (d - b) / m` with m = 1.00901 and b = 14.477 mm, then
`h = (H_ref - d' - t_floater) x K` with H_ref = 389 mm and floater 1 mm. A 3-sample median rejects glitch
samples (two of 25 fills contained glitches with a standard deviation of 24 mm and 70 mm).

## 10. Diagnostic tool

`pwm_probe.c` drives one driver channel at a fixed count for 10 s, with the same pins and a 192-count cap.
Stop Simulink first.

```
gcc pwm_probe.c -o pwm_probe -lwiringPi
./pwm_probe pump 149
./pwm_probe valve 192
```

It was written to check which output terminals each PWM pin drives. The channel mapping was confirmed correct.

## 11. Work log: what was changed and why

| # | Change | Files |
|---|---|---|
| 1 | Found that `pumpV` and `valveV` never reached the PWM: the model sent fixed counts and used the volts as on/off only. | `hw_actuators_block.m` |
| 2 | Wrote a bench diagnostic to test which terminals each PWM pin drives. | `pwm_probe.c` |
| 3 | Pump volts now set the PWM: first a linear scale, then a measured table from the multimeter data. | `hw_actuators_block.m` |
| 4 | Raised the pump count limit from 149 to 167 so 12 V can be reached. | `bench_mixr1.json`, `act2_wrapper.c`, `hw_actuators_block.m` |
| 5 | Created tunable student parameters so Dashboard sliders can change values mid-run. | `mixr1_setup.m` |
| 6 | Moved the sensor to I2C bus 1. The program opens `/dev/i2c-1`. | `platform.c` |
| 7 | Corrected the pump enable pin (GPIO 18) and added the valve's own enable (GPIO 14). | `act2_wrapper.c` (commit `ac23945`) |
| 8 | Added the pump flow calibration (663.1 L/h at 12 V) and flow-based student control. | `bench_mixr1.json`, `mixr1_setup.m` |
| 9 | Drew the hysteresis explanation figures. | `../hysteresis_figures.png`, `../hysteresis_figures.svg` |
| 10 | Built the thesis slide deck for the Simulink deployment section (from Chapter 6). | Artifact: https://claude.ai/artifact/3idU6AXvMLQMnddSNxPLao |

## 12. Open items and known inconsistencies

**Decide before the defense**

1. **Fixed or adjustable pump.** The manuscript says the pump is driven at one fixed level (about 6 V) and the
   valve at about 12 V. The current build makes the pump adjustable. Choose which to present and make the
   manuscript, slides and code agree.
2. **Enable pins disagree in the manuscript.** Table 4.2 and section 5.3.2 give pump enable GPIO 14 and
   mixer enable GPIO 18. Table 6.7 and `act2_wrapper.c` use pump 18 and solenoid 14. Make them match.
3. **`min_V` is 1, but flow is only supported from 6 V.** The other study observed linearity down to 6 V.
   Set `min_V` to 6 to keep students in the validated range, and set the slider to 330 to 660 L/h.

**Limits and unverified items**

4. The 167-count / 12.0 V pump point is extrapolated. The pump has not been run above 149 counts.
5. The count-to-volt relation has not been checked with an oscilloscope.
6. Pump flow below 6 V is an extrapolation.
7. Delivered flow in the tank is lower than the free-flow value. In the thesis hysteresis test the pump
   delivered about 414 to 486 L/h at what was then a 6 V command.
8. The pump ceiling trip was exercised in simulation only. A full-flow run on the apparatus was not done.
9. `max_run_s` = 1800 s is a placeholder, pending a measured duty-cycle rating.
10. The hysteresis test in the manuscript predates the interface refactor and used a commanded-voltage drive.

**Housekeeping**

11. The Drain position (mode 3) is on the student knob, but the manuscript calls it instructor-only.
12. The band clamp in the Controller is 0 to 50 %, but students are meant to use 5 to 10 %.
13. `claude_context/` holds stale copies (for example `platform.c` still opens `/dev/i2c-3`). They are not
    part of the build.
14. Old v1 files remain in the folder (`fc.m`, `fc_preset.m`, `init_params.m`, `load_tof_cal.m`,
    `act_wrapper.*`, `ctl_wrapper.*` and the older models). They are unused by V2.
15. The Simulink edits (Edit blocks, the flow Gain, the new slider range) are done in the model by hand and
    are not in this repository until the `.slx` is saved.
