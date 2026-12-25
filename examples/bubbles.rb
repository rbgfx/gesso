# frozen_string_literal: true

size 320, 200
random_seed 7
bubbles = Array.new(28) { { x: random(320), y: random(200), radius: random(5, 24), speed: random(0.4, 1.6), phase: random(6) } }

setup { smooth }

draw do
  background "#101827"
  stroke_weight 2
  bubbles.each do |bubble|
    bubble[:y] -= bubble[:speed]
    bubble[:y] = height + bubble[:radius] if bubble[:y] < -bubble[:radius]
    x = bubble[:x] + Math.sin(frame_count * 0.03 + bubble[:phase]) * 8
    fill 120, 190, 240, 60
    stroke 170, 220, 255, 170
    circle x, bubble[:y], bubble[:radius]
    no_stroke
    fill 255, 255, 255, 190
    circle x - bubble[:radius] * 0.35, bubble[:y] - bubble[:radius] * 0.35, bubble[:radius] * 0.18
  end
end
