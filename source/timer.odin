package fstrength

import rl "vendor:raylib"
import log "core:log"

timer_handle_num: int = 0

TimerManager :: struct {
    timers: map[TimerHandle]Timer,
}

TimerHandle :: struct {
    handle_num: int,
}

Timer :: struct {
    time_interval: f32,
    b_looping: bool,
    on_elapsed: proc(),
    
    elapsed: f32,
}

make_timer_manager :: proc(allocator := context.allocator, loc := #caller_location) -> ^TimerManager {
    new_manager := new(TimerManager, allocator, loc)
    new_manager.timers = make(map[TimerHandle]Timer)
    return new_manager
}

destroy_timer_manager :: proc(timer_manager: ^TimerManager) {
    if timer_manager == nil {
        return
    }
    
    delete(timer_manager.timers)
    free(timer_manager)
}

tick_timers :: proc(timer_manager: ^TimerManager, delta_time: f32) {
    to_remove := make([dynamic]TimerHandle, context.temp_allocator)
    defer delete(to_remove)
    
    for handle, &timer in timer_manager.timers {
        timer.elapsed += delta_time
        if timer.elapsed >= timer.time_interval {
            if timer.on_elapsed != nil {
                timer.on_elapsed()
            } else {
                log.warn("Timer callback is no longer valid, timer will be removed!")
                append(&to_remove, handle)
            }
            
            if timer.b_looping {
               timer.elapsed = timer.elapsed - timer.time_interval 
            } else {
                append(&to_remove, handle)
            }
        }
    }
    
    for key in to_remove {
        remove_timer_by_handle(timer_manager, key)
    }
}

make_timer :: proc(timer_manager: ^TimerManager, time_interval: f32, b_looping: bool, on_elaped_callback: proc()) -> TimerHandle {
    if timer_manager == nil {
        return TimerHandle{-1}
    }
    
    if time_interval <= 0 || on_elaped_callback == nil {
        log.error("Could not create timer with invalid time interval or on_elapsed_callback!")
        return TimerHandle{-1}
    }
    
    new_timer_handle: TimerHandle = {timer_handle_num + 1}
    timer_manager.timers[new_timer_handle] = {time_interval, b_looping, on_elaped_callback, 0}
    return new_timer_handle
}

remove_timer_by_handle :: proc(timer_manager: ^TimerManager, timer_handle: TimerHandle) {
    if timer_manager == nil {
        return
    }
    
    delete_key(&timer_manager.timers, timer_handle)
}