# -----------------------------------------------------------------------------
# Out-of-context synthesis + utilisation / timing reports for one IP.
#
#   vivado -mode batch -source vivado/synth_ooc.tcl -tclargs <ip> [part] [clk_MHz]
#   e.g.   vivado -mode batch -source vivado/synth_ooc.tcl -tclargs sync_fifo xc7a35tcpg236-1 300
# Runs synthesis, place and route (out of context: only the clock is constrained,
# so the timing reported is register-to-register).
#
# Reports land in build/reports/<ip>/ . Override generics by editing the
# `generics` list below (or pass a -generic list to synth_design).
# -----------------------------------------------------------------------------
set ip   [lindex $argv 0]
set part [expr {[llength $argv] > 1 ? [lindex $argv 1] : "xc7a35tcpg236-1"}]
set mhz  [expr {[llength $argv] > 2 ? [lindex $argv 2] : 300}]

set root  [file normalize [file join [file dirname [info script]] ..]]
set ipdir [file join $root ip $ip]
source [file join $ipdir ip.tcl]
set rpt [file join $root build reports $ip]
file mkdir $rpt

# RTL only (skip testbenches)
if {[file exists [file join $ipdir sim.f]]} {
    set fh [open [file join $ipdir sim.f]]
    foreach line [split [read $fh] "\n"] {
        set line [string trim $line]
        if {$line eq "" || [string match "tb/*" $line]} continue
        read_verilog [file normalize [file join $ipdir $line]]
    }
    close $fh
} else {
    foreach f [glob [file join $ipdir rtl *.v]] { read_verilog $f }
}

set generics {}
# optional, set in ip/<name>/ip.tcl
if {[info exists IP_GENERICS]} { set generics $IP_GENERICS }
set gargs {}
foreach g $generics { lappend gargs -generic $g }
synth_design -top $IP_TOP -part $part -mode out_of_context {*}$gargs

# one clock constraint on every clock-like port
set period [expr {1000.0 / $mhz}]
foreach p [get_ports -quiet {clk aclk wclk rclk}] {
    create_clock -name [get_property NAME $p] -period $period $p
}

# Implement (place and route) so the timing numbers are post-route, not estimates.
# Set IMPL=0 in the environment to stop after synthesis.
if {![info exists ::env(IMPL)] || $::env(IMPL) ne "0"} {
    opt_design
    place_design
    phys_opt_design
    route_design
    phys_opt_design
}
report_utilization    -file [file join $rpt utilization.rpt]
report_timing_summary -file [file join $rpt timing.rpt] -max_paths 5
puts "Reports written to $rpt"
