#------------------------------------------------------------------------------
# wave_screenshots.tcl - Vivado 2023.1, GUI mode
#
# Opens a waveform database written by scripts/run_sim_waves.tcl, applies each
# prepared wave configuration (build/waves/views_<tag>/*.wcfg) and saves a
# screenshot of the Vivado window to docs/waveforms/.
#
#   vivado -mode gui -source scripts/wave_screenshots.tcl -tclargs <tag> <name filter>
#
# Vivado 2023.1 has no Tcl command for the waveform zoom; the zoom range stored
# in a wave configuration is the only handle.  The first configuration opened
# in a session is scaled differently from the following ones, so one is opened
# and closed as a warm-up, and the range Vivado really shows is logged.
#------------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
set root       [file dirname $script_dir]
source [file join $script_dir release.tcl]
set output [adc_output $root]
set waves [file join $output waves]
set shots [file join $output waveforms]
file mkdir $shots

set tag 125msps
if {$argc > 0} { set tag [lindex $argv 0] }
set filter ""
if {$argc > 1} { set filter [lindex $argv 1] }

open_wave_database $waves/tb_ad9653_axis_$tag.wdb

set views [lsort [glob $root/build/waves/views_$tag/${filter}*.wcfg]]
catch {
    open_wave_config [lindex $views 0]
    after 1500
    close_wave_config -force
}

set result [open $waves/screenshot_log.txt a]
foreach wcfg $views {
    set name [file rootname [file tail $wcfg]]
    if {[catch {open_wave_config $wcfg} message]} {
        puts $result "$name open failed: $message"
        continue
    }
    after 2500
    save_wave_config $waves/applied_view.wcfg
    set handle [open $waves/applied_view.wcfg r]
    set applied [read $handle]
    close $handle
    regexp {ZoomStartTime time="([^"]+)"} $applied -> zoom_from
    regexp {ZoomEndTime time="([^"]+)"} $applied -> zoom_to
    puts $result "$name : shows $zoom_from .. $zoom_to"
    set png [file nativename $shots/$name.png]
    catch {exec powershell -NoProfile -ExecutionPolicy Bypass \
        -File [file nativename $script_dir/capture_vivado_window.ps1] -OutFile $png -DelaySeconds 4} message
    puts $result "$name : $message"
    flush $result
    catch {close_wave_config -force}
}
close $result
exit
