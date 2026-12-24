# cdc_sync - User Guide

## 1. Overview
`cdc_sync` is an N-stage flip-flop synchroniser that brings an asynchronous (or different-clock-domain)
signal into the `clk` domain with a quantifiably low probability of metastability reaching downstream logic.
It is the building block used by `async_fifo`.

| Item | Value |
|------|-------|
| Language | Verilog-2001 |
| Clocks | 1 (destination clock `clk`) |
| Reset | none (flops initialise to 0 in the bitstream; not needed for correct operation) |
| Latency | `STAGES` clock cycles (default 2) |

## 2. Block diagram
```
 d --->[FF]--->[FF]--->...--->[FF]---> q          all flops: clk, ASYNC_REG="TRUE"
        s0      s1             s(N-1)
```

## 3. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `W` | 1 | Number of bits synchronised (each bit has its own chain). |
| `STAGES` | 2 | Number of flip-flops, >= 2. Use 3 for very high clock rates / ASIC-style MTBF margin. |

## 4. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk` | in | 1 | Destination-domain clock. |
| `d` | in | W | Signal from the other domain (no logic between source flop and this input). |
| `q` | out | W | Synchronised signal, `STAGES` cycles delayed. |

## 5. Usage rules (important)
* **Only single-bit signals, or buses that change at most one bit per sample (Gray code / one-hot), may use `W > 1`.**
  A binary counter or arbitrary bus crossing through `cdc_sync` can be captured in an inconsistent state.
* The source must come directly from a flip-flop in the source domain (no combinational logic before `d`).
* A pulse shorter than one destination clock period can be missed. For pulses use a toggle synchroniser
  (toggle in source domain, `cdc_sync`, edge-detect in destination) or a handshake.
* The synchroniser output may be 1 cycle early or late relative to a "perfect" crossing - design the
  receiving logic for either.

## 6. Instantiation
```verilog
cdc_sync #(.W(1), .STAGES(2)) u_sync_en (
    .clk (clk_b),
    .d   (enable_clk_a),     // direct flop output of clk_a domain
    .q   (enable_clk_b)
);
```

## 7. Vivado integration
* The flops carry `(* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)`. Vivado then places the chain in one slice,
  does not retime or convert it to a shift register, and `report_cdc` recognises it as a safe synchroniser.
* Add a constraint on the crossing so timing analysis does not try to close the asynchronous path, e.g.
```tcl
set_false_path -to [get_cells -hier -filter {NAME =~ *u_sync_en/sr_reg[0]*}]
# or, when the delay between domains must still be bounded:
set_max_delay -datapath_only 4.0 -to [get_cells -hier -filter {NAME =~ *u_sync_en/sr_reg[0]*}]
```

## 8. Verification
Exercised indirectly by the `async_fifo` testbench (3000 words, unrelated clocks, random traffic).
There is no stand-alone testbench because metastability cannot be modelled in RTL simulation.

## 9. Limitations
No reset (by design). Not a substitute for a proper CDC architecture for multi-bit data - use `async_fifo`.

## FPGA and ASIC target
With `TARGET = "FPGA"` the stages carry `ASYNC_REG`/`SHREG_EXTRACT` attributes and a defined power-up value (`INIT`). With `TARGET = "ASIC"` they are plain flip-flops with no attributes and no power-up value (silicon has none): the output is undefined for the first `STAGES` clocks after power-up. In the ASIC back end place the stages adjacent, keep logic out between them and put a max-delay or synchroniser-cell constraint on the crossing. The testbench checks the zero power-up value in FPGA mode only. Run `python scripts/run_tests.py --target ASIC cdc_sync` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of cdc_sync](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 0 | 2 | 0 | 0 | +2.946 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of cdc_sync](fig_waveform.svg)

<!-- perf:end -->
