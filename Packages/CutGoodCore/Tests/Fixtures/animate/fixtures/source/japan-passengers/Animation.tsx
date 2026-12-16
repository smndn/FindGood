// Hand-written source for fixtures/japan-passengers.job.json, to drive the engine without an agent.
// Built from the kit the way KIT.md says an agent should.
import React from 'react';
import { useCurrentFrame } from 'remotion';
import { Stage, Box, Value, Note, Label, Source, kitBox, useStage, useBrand, progress, enter, stagger, useDurations, countUp } from '@kit';

// From the job's data: thousands of passengers.
const DATA = [
  { year: 1960, value: 1120.215 },
  { year: 1965, value: 5177.802 },
  { year: 1970, value: 14675.143 },
  { year: 1975, value: 25027.369 },
  { year: 1980, value: 40907.195 },
  { year: 1985, value: 44395 },
  { year: 1990, value: 64466 },
];
const MAX = 70000;

export const Animation: React.FC = () => {
  const frame = useCurrentFrame();
  const stage = useStage();
  const b = useBrand();
  const d = useDurations();
  const plot = stage.cell(1, 7, 2, 8);
  const slot = plot.width / DATA.length;
  const start = (i: number) => stagger(i, Math.round(d.stagger * 0.6), 10);
  const lastEnds = start(DATA.length - 1) + d.grow;
  return (
    <Stage>
      <svg width={stage.width} height={stage.height} style={{ position: 'absolute', inset: 0 }}>
        {DATA.map((row, i) => {
          const h = (row.value / MAX) * plot.height * progress(frame, start(i), d.grow);
          const last = i === DATA.length - 1;
          return (
            <rect key={row.year} {...kitBox(`bar ${row.year}`, 'mark')} x={plot.x + slot * i + slot * 0.2} width={slot * 0.6}
                  y={plot.y + plot.height - h} height={h} fill={b.color(last ? 'emphasis' : 'bars')} />
          );
        })}
      </svg>
      {DATA.filter((_, i) => i % 2 === 0).map((row) => {
        const i = DATA.indexOf(row);
        return (
          <Label key={row.year} align="center" color={i === DATA.length - 1 ? 'emphasis' : 'muted'}
                 at={{ x: plot.x + slot * i, y: plot.y + plot.height + stage.px(12), width: slot, height: stage.px(48) }}>
            {String(row.year)}
          </Label>
        );
      })}
      <Value name="value 1990" size={56} emphasis align="center"
             at={{ x: plot.x + slot * 6 - slot * 0.3, y: plot.y + plot.height - (64466 / MAX) * plot.height - stage.px(80), width: slot * 1.6, height: stage.px(70) }}
             style={enter(frame, start(6) + Math.round(d.grow * 0.6), d.enter)}>
        {`${(countUp(64.466, progress(frame, start(6), d.grow))).toFixed(1)}M`}
      </Value>
      <Box name="payoff" at={stage.cell(9, 4, 3, 5)} style={enter(frame, lastEnds, d.settle)}>
        <Value size={200} emphasis>58×</Value>
        <Note>as many passengers<br />in 1990 as in 1960</Note>
      </Box>
      <Source>Japan, domestic air passengers per year. Source: MLIT, via Statistics Bureau of Japan</Source>
    </Stage>
  );
};
