package fstrength

import "core:fmt"

import rl "vendor:raylib"
import log "core:log"

b_running: bool

main :: proc(){
    rl.InitWindow(800, 1000, "fstrength")
    defer rl.CloseWindow()
    
    rl.SetTargetFPS(60)

    context.logger = log.create_console_logger()
    defer log.destroy_console_logger(context.logger)
    
    timer_manager := make_timer_manager()
    defer destroy_timer_manager(timer_manager)
    
    workout := make_workout()
    defer destroy_workout(workout)
    
    b_finished_workout: bool
    b_running = true
    for b_running && !rl.WindowShouldClose() {
        tick_timers(timer_manager, rl.GetFrameTime())
        
        rl.BeginDrawing()
        rl.ClearBackground(rl.Color{20, 18, 16, 255})
        
        if rl.IsKeyPressed(.ESCAPE) {
            b_running = false
        }
        
        if !workout.b_started {
            rl.DrawText("Press ANY KEY to start the workout...", 60, 60, 20, rl.WHITE)
        }
        
        if !workout.b_started && rl.GetKeyPressed() != .KEY_NULL {
            b_success := begin_workout(workout)
            if !b_success {
                rl.DrawText("Workout has no exercises!", 60, 60, 20, rl.WHITE)
            }
        }
        
        if workout.b_started {
            b_finished_workout = !process_workout(workout)
        }
        
        if b_finished_workout {
            rl.DrawText("Workout finished, press any key to exit...", 60, 60, 20, rl.WHITE)
            if rl.GetKeyPressed() != .KEY_NULL {
                b_running = false
            }
        }
        
        free_all(context.temp_allocator)

        rl.DrawText("Press ESC to exit...", 820, 480, 18, rl.WHITE)
        rl.EndDrawing()
    }
}

