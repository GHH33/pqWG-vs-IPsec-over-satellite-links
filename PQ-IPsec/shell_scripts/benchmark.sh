#!/bin/bash

certificate=$1
proposal=$2
constraint=$3
iterations=$4

output_file="$HOME/measurements/${certificate}_${proposal}_${constraint}.txt"
sleep_duration=0.1  # Adjust the sleep duration as needed (in seconds)
for i in $(seq 1 $iterations); do
  start=$(date +%s.%N)
  swanctl --initiate --ike home
  end=$(date +%s.%N)
  runtime=$(echo "$end - $start" | bc -l)
  echo "$runtime" >> "$output_file"
  sleep $sleep_duration
  swanctl --terminate --ike home
done