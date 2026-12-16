// Hand-written source for fixtures/777-seats.job.json: the owner-approved seats animation
// (apps/graphics/src/kit/demo/DemoSeats.tsx) as an agent would write it, importing from @kit.
// The worker must judge it good: its grids fill a column at a time, which is a fill, not a jump.
import React from 'react';
import { useCurrentFrame } from 'remotion';
import { Box, Counter, Label, PictogramGrid, Source, Stage, progress, useDurations, useFill, useStage } from '@kit';

const BANDS = [
  { count: 301, name: 'International 777' },
  { count: 514, name: 'ANA domestic 777' },
];

export const Animation: React.FC = () => {
  const frame = useCurrentFrame();
  const stage = useStage();
  const d = useDurations();
  const fill = useFill({ start: 30, total: 514, rate: 90 });
  return (
    <Stage>
      {BANDS.map((band, k) => {
        const row = 1 + k * 5;
        const hot = k === 1;
        return (
          <React.Fragment key={band.name}>
            <Box name={`${band.name} block`} at={stage.cell(1, 3, row, 4)} style={{ display: 'flex', flexDirection: 'column', justifyContent: 'center', opacity: progress(frame, 4 + k * 8, d.enter) }}>
              <Counter to={band.count} value={fill.count(band.count)} size={150} emphasis={hot} style={{ width: 'fit-content', opacity: progress(frame, 22, 12) }} />
              <Label style={{ width: 'fit-content', marginTop: stage.px(14) }}>{band.name}</Label>
            </Box>
            <PictogramGrid
              count={band.count}
              capacity={514}
              rows={10}
              at={stage.cell(4, 9, row, 4)}
              shown={fill.shown}
              name={`${band.name} seats`}
              highlight={hot ? { from: 301, bracket: '213 more', bracketAt: fill.end + 4 } : undefined}
            />
          </React.Fragment>
        );
      })}
      <Source>Seats per flight. Sources: ANA seat map (777-300 domestic, 514); Boeing (777-200ER, typical three-class, 301)</Source>
    </Stage>
  );
};
