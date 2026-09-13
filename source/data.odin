package fstrength

import "core:container/queue"
import "core:strings"
import "core:fmt"

import rl "vendor:raylib"

rep_timer_start: f64

RepType :: enum {
    None = 0,

    Hold,
    Count
}

Rep :: struct {
    description: string,
    type: RepType,
    magnitude: int, // either hold time in seconds or count, based on rep_type

    magnitude_elapsed: int,
    b_active: bool,
}

Exercise :: struct {
    name: string,
    description: string,
    break_magnitude_seconds: int,
    reps: queue.Queue(Rep),

    current_rep: Rep,
    b_active: bool,
}

Workout :: struct {
    current_exercise: Exercise,
    grace_perioud_seconds: int,
    break_magnitude_seconds: int,
    exercises: queue.Queue(Exercise),

    b_started: bool,
}

make_workout :: proc(allocator := context.allocator, loc := #caller_location) -> ^Workout {
    workout := new(Workout, allocator, loc)
    temp_construct_workout(workout)
    return workout
}

destroy_workout :: proc(workout: ^Workout) {
    if workout == nil {
        return
    }
    
    for i in 0..<queue.len(workout.exercises) {
        exercise := queue.get(&workout.exercises, i)
        queue.destroy(&exercise.reps)
    }
    queue.destroy(&workout.exercises)
    free(workout)
}

begin_workout :: proc(workout: ^Workout) -> bool {
    if queue.len(workout.exercises) > 0 {
        workout.b_started = true
        process_workout(workout)
        return true
    }
    return false
}

process_workout :: proc(workout: ^Workout) -> bool {
    b_success: bool
    if workout.current_exercise.b_active == false {
        b_success = begin_new_exercise(workout)
    } else {
        b_success = process_exercise(&workout.current_exercise)
    }
    return b_success
}

begin_new_exercise :: proc(workout: ^Workout) -> bool {
    b_success: bool
    if queue.len(workout.exercises) > 0 {
        workout.current_exercise = queue.pop_back(&workout.exercises)
        workout.current_exercise.b_active = true

        b_success = process_exercise(&workout.current_exercise)
    }
    return b_success
}

process_exercise :: proc(exercise: ^Exercise) -> bool {
    b_success: bool
    if exercise.current_rep.b_active == false {
        b_success = begin_new_rep(exercise)
    } else {
        b_success = process_rep(&exercise.current_rep)
    }

    rl.DrawText(strings.clone_to_cstring(exercise.description), 20, 150, 36, rl.WHITE)
    return b_success
}

begin_new_rep :: proc(exercise: ^Exercise) -> bool {
    b_success: bool
    if queue.len(exercise.reps) > 0 {
        exercise.current_rep = queue.pop_back(&exercise.reps)
        exercise.current_rep.b_active = true

        if exercise.current_rep.type == RepType.Hold {
            rep_timer_start = rl.GetTime()
        }

        b_success = process_rep(&exercise.current_rep)
    }
    return b_success
}

process_rep :: proc(rep: ^Rep) -> bool {
    if rep == nil {
        return false
    }

    rl.DrawText(strings.clone_to_cstring(rep.description), 20, 200, 36, rl.WHITE)

    switch rep.type {
    case RepType.Hold:
        rep.magnitude_elapsed = int(rl.GetTime() - rep_timer_start)
        rl.DrawText(fmt.ctprintf("Time left: %d", rep.magnitude - rep.magnitude_elapsed),
        20, 500, 52, rl.WHITE)

        if rep.magnitude_elapsed >= rep.magnitude {
            rep.b_active = false
            return false
        }
    case RepType.Count:
        rl.DrawText(fmt.ctprintf("Reps: %d", rep.magnitude),
        20, 500, 52, rl.WHITE)

        if rl.IsKeyPressed(.SPACE) {
            rep.b_active = false
            return false
        }
    case RepType.None:
        return false
    }
    
    return true
}

temp_construct_workout :: proc(workout: ^Workout) {
    left_hand_rep_1: Rep = {"Left Hand;\n Half Crimp;\n 17mm edge;\n 10 seconds", RepType.Hold, 10, 0, false}
    right_hand_rep_1: Rep = {"Right Hand;\n Half Crimp;\n 17mm edge;\n 10 seconds", RepType.Hold, 10, 0, false}

    first_exercise: Exercise = {name = "Half Crimp 17mm", description = "Half Crimp; 17mm edge; 10 seconds"}
    queue.push_back(&first_exercise.reps, left_hand_rep_1)
    queue.push_back(&first_exercise.reps, right_hand_rep_1)

    queue.push_back(&workout.exercises, first_exercise)

    left_hand_rep_2: Rep = {"Left Hand;\n Full Crimp;\n 17mm edge;\n 10 seconds", RepType.Hold, 10, 0, false}
    right_hand_rep_2: Rep = {"Right Hand;\n Full Crimp;\n 17mm edge;\n 10 seconds", RepType.Hold, 10, 0, false}

    second_exercise: Exercise = {name = "Full Crimp 17mm", description = "Full Crimp; 17mm edge; 10 seconds"}
    queue.push_back(&second_exercise.reps, left_hand_rep_2)
    queue.push_back(&second_exercise.reps, right_hand_rep_2)

    queue.push_back(&workout.exercises, second_exercise)

    left_hand_rep_3: Rep = {"Left Hand;\n 25mm 2 finger edge;\n 10 seconds", RepType.Hold, 10, 0, false}
    right_hand_rep_3: Rep = {"Right Hand;\n 25mm 2 finger edge;\n 10 seconds", RepType.Hold, 10, 0, false}

    third_exercise: Exercise = {name = "25mm 2 finger edge", description = "25mm 2 finger edge; 10 seconds"}
    queue.push_back(&third_exercise.reps, left_hand_rep_3)
    queue.push_back(&third_exercise.reps, right_hand_rep_3)

    queue.push_back(&workout.exercises, third_exercise)
}