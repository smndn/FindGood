#!/bin/zsh
# Builds the finished B-roll drive, hands-off. For each trip on the RAID, newest first:
#   1. classify: free facts, sheets and transcript, the pre-screen, then Opus 5.5 (each clip read once);
#   2. accept: undecided Definitely and Likely B-roll become keeps (hand decisions are never touched);
#   3. copy: kept clips go onto the FindGood drive, whole, with their sidecars and sheets.
# Safe to stop and run again: finished clips and copies are skipped.
# The released app's CLI unless FINDGOOD_CLI points at another build (e.g. /tmp/xcode-dd/findgood-spm/findgood).
B=${FINDGOOD_CLI:-/Applications/FindGood.app/Contents/Helpers/findgood}
SRC=/Volumes/LocalRAID/FlightFormula/RawFootage
LIB=/Volumes/FindGood
LOGS=~/FindGood/logs
TRIPS=(JULY-26 OCT-26 MAY-26 MAR-APR-26 DEC-25 OCT-25 SEP-25 AUG-25 MAY-25 APR-25 MAR-25 FEB-25 DEC-24 NOV-24 OCT-24 JULY-24
       FEB-24 JANUARY-24 VIETNAM-AUGUST23 JAPAN-OCTOBER23 JUNE-23 APR-23 AA-Footage RandomDayOutSydney MalaysiaNewBusiness360
       "PanasonicDump(ToBeSorted)" GREENSCREENASSETS)
for trip in $TRIPS; do
  echo "=== $trip $(date)" >> $LOGS/classify-all.log
  $B index --source $SRC --library $LIB --only "$trip/" > "$LOGS/classify-$trip.log" 2>&1
  tail -1 "$LOGS/classify-$trip.log" >> $LOGS/classify-all.log
  if grep -q "^Paused" "$LOGS/classify-$trip.log"; then echo "=== paused: both AI services hit their limits $(date)" >> $LOGS/classify-all.log; exit 0; fi
  $B accept --library $LIB --only "$trip/" >> $LOGS/classify-all.log 2>&1
  $B copy --library $LIB --only "$trip/" > "$LOGS/copy-$trip.log" 2>&1
  tail -1 "$LOGS/copy-$trip.log" >> $LOGS/classify-all.log
done
echo "=== all trips done $(date)" >> $LOGS/classify-all.log
