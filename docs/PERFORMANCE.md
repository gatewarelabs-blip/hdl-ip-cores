# Measured results

Post-route, out-of-context Vivado 2026.2 runs for **xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2)** with a 300 MHz clock constraint, default parameters of each core's primary module. Fmax = 1 / (period - WNS), shown as `>800` when it exceeds what a clock tree can use. Indicative figures, not sign-off numbers.

![Fmax of every core](fmax_all.svg)

| IP | LUT | FF | DSP | BRAM | WNS @ 300 MHz (ns) | Est. Fmax (MHz) | Timing |
|---|---:|---:|---:|---:|---:|---:|---|
| aes | 1280 | 2580 | 0 | 6 | +0.488 | 351 | met |
| async_fifo | 29 | 49 | 0 | 0 | +2.178 | >800 | met |
| axi_dma | 170 | 162 | 0 | 0 | +0.686 | 378 | met |
| axil_apb_bridge | 33 | 94 | 0 | 0 | +2.456 | >800 | met |
| axil_crossbar | 255 | 21 | 0 | 0 | +1.687 | 607 | met |
| axil_regfile | 84 | 290 | 0 | 0 | +1.656 | 596 | met |
| axis_fifo | 76 | 92 | 0 | 0.5 | +1.325 | 498 | met |
| bch | 71 | 63 | 0 | 0 | +1.928 | 712 | met |
| cdc_sync | 0 | 2 | 0 | 0 | +2.946 | >800 | met |
| cic_decimator | 260 | 410 | 0 | 0 | +2.342 | >800 | met |
| cic_interpolator | 218 | 308 | 0 | 0 | +2.027 | 766 | met |
| cordic | 882 | 890 | 0 | 0 | +2.076 | 795 | met |
| crc_gen | 53 | 32 | 0 | 0 | +2.255 | >800 | met |
| d2d_bridge | 438 | 887 | 0 | 0 | +0.606 | 367 | met |
| ddc | 1428 | 1800 | 2 | 0 | +0.877 | 407 | met |
| dram_ctrl | 583 | 819 | 0 | 0 | +0.131 | 312 | met |
| duc | 1376 | 1614 | 2 | 0 | +1.766 | 638 | met |
| eth_mac | 237 | 262 | 0 | 0 | +1.049 | 438 | met |
| fft | 797 | 761 | 20 | 3 | +0.531 | 357 | met |
| fir_filter | 38 | 1 | 16 | 0 | +2.446 | >800 | met |
| fpu | 734 | 506 | 2 | 0 | +0.647 | 372 | met |
| gpio | 218 | 208 | 0 | 0 | +1.535 | 556 | met |
| i2c_master | 59 | 76 | 0 | 0 | +1.829 | 665 | met |
| i2c_slave | 52 | 37 | 0 | 0 | +1.966 | 731 | met |
| i3c_basic | 324 | 212 | 0 | 0 | +0.990 | 427 | met |
| intc | 75 | 69 | 0 | 0 | +1.926 | 711 | met |
| interleaver | 96 | 53 | 0 | 0 | +1.606 | 579 | met |
| ldpc | 274 | 94 | 0 | 1 | +0.276 | 327 | met |
| matmul | 281 | 288 | 14 | 0 | +0.998 | 428 | met |
| nco_dds | 932 | 948 | 0 | 0 | +1.986 | 742 | met |
| noc_router | 1928 | 770 | 0 | 0 | +0.083 | 308 | met |
| pcie_endpoint | 407 | 226 | 0 | 0 | +0.785 | 392 | met |
| pwm | 239 | 276 | 0 | 0 | +1.037 | 435 | met |
| qspi_flash | 449 | 453 | 0 | 0 | +1.322 | 497 | met |
| reed_solomon | 1654 | 968 | 0 | 0.5 | +0.475 | 350 | met |
| riscv_rv32i | 901 | 411 | 0 | 4 | +0.740 | 386 | met |
| rr_arbiter | 15 | 4 | 0 | 0 | +2.509 | >800 | met |
| scrambler | 12 | 16 | 0 | 0 | +2.703 | >800 | met |
| sha3 | 4618 | 1649 | 0 | 0 | +0.563 | 361 | met |
| spi_master | 394 | 152 | 0 | 0 | +1.347 | 503 | met |
| spi_slave | 166 | 118 | 0 | 0 | +1.644 | 592 | met |
| sram_ctrl | 38 | 76 | 0 | 0 | +1.904 | 700 | met |
| sync_fifo | 29 | 19 | 0 | 0 | +1.754 | 633 | met |
| timer | 266 | 305 | 0 | 0 | +1.442 | 529 | met |
| uart | 52 | 59 | 0 | 0 | +1.786 | 646 | met |
| udp_ip | 1121 | 1195 | 0 | 0.5 | +0.256 | 325 | met |
| usb_device | 523 | 492 | 0 | 0 | +0.436 | 345 | met |
| vga_timing | 18 | 53 | 0 | 0 | +2.154 | >800 | met |
| viterbi | 4089 | 4166 | 0 | 0 | +0.945 | 419 | met |
| watchdog | 310 | 329 | 0 | 0 | +1.303 | 493 | met |

50 of 50 measured cores meet 300 MHz.
