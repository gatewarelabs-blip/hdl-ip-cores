# -----------------------------------------------------------------------------
# Create a Vivado project for one IP (sources + testbench + xsim settings).
#
#   vivado -mode batch -source vivado/create_project.tcl -tclargs <ip> [part] [gui]
#   e.g.   vivado -mode batch -source vivado/create_project.tcl -tclargs uart
#
# Default part: xc7a35tcpg236-1 (Digilent Basys 3). Any installed part works.
# Add "sim" as 4th arg to also run the xsim behavioural simulation.
# -----------------------------------------------------------------------------
set ip   [lindex $argv 0]
set part [expr {[llength $argv] > 1 ? [lindex $argv 1] : "xc7a35tcpg236-1"}]
set run_sim [expr {[lsearch $argv "sim"] >= 0}]

set root [file normalize [file join [file dirname [info script]] ..]]
set ipdir [file join $root ip $ip]
if {![file isdirectory $ipdir]} { error "unknown IP '$ip' (see ip/ folder)" }
source [file join $ipdir ip.tcl]          ;# defines IP_TOP, IP_TB

set projdir [file join $root build vivado $ip]
create_project -force $ip $projdir -part $part

# parse sim.f : files under /tb/ go to sim_1, the rest to sources_1
set fh [open [file join $ipdir sim.f]]
foreach line [split [read $fh] "\n"] {
    set line [string trim $line]
    if {$line eq ""} continue
    set f [file normalize [file join $ipdir $line]]
    if {[string match "*/tb/*" $f]} { add_files -fileset sim_1 $f } else { add_files -fileset sources_1 $f }
}
close $fh
# IPs that have no sim.f entry (cdc_sync) -> add rtl directly
if {[llength [get_files -quiet -of_objects [get_filesets sources_1]]] == 0} {
    add_files -fileset sources_1 [glob [file join $ipdir rtl *.v]]
}

set_property top $IP_TOP [get_filesets sources_1]
if {$IP_TB ne ""} {
    set_property top $IP_TB [get_filesets sim_1]
    set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
}
update_compile_order -fileset sources_1
puts "Project created: $projdir/$ip.xpr"

if {$run_sim && $IP_TB ne ""} {
    launch_simulation
    run all
    close_sim
}
