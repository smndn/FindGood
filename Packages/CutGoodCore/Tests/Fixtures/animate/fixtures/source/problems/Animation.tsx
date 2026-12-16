// Deliberately wrong, to show the engine catching it: a bar that starts at full speed and stops
// dead (EASE.out, then linear), a label on top of the bar, and a note in YouTube's control strip.
import React from 'react';
import { useCurrentFrame } from 'remotion';
import { Stage, Label, Note, kitBox, useStage, useBrand, progress, EASE } from '@kit';

export const Animation: React.FC = () => {
  const frame = useCurrentFrame();
  const stage = useStage();
  const b = useBrand();
  const plot = stage.cell(2, 4, 2, 8);
  const h = plot.height * progress(frame, 20, 30, EASE.out);
  const w = plot.width * progress(frame, 60, 30, EASE.linear);
  return (
    <Stage>
      <svg width={stage.width} height={stage.height} style={{ position: 'absolute', inset: 0 }}>
        <rect {...kitBox('fast bar', 'mark')} x={plot.x} y={plot.y + plot.height - h} width={plot.width / 3} height={h} fill={b.color('emphasis')} />
        <rect {...kitBox('linear bar', 'mark')} x={stage.cell(7, 5, 1, 1).x} y={plot.y} width={w * 0.9} height={stage.px(60)} fill={b.color('bars')} />
      </svg>
      <Label at={{ x: plot.x, y: plot.y + plot.height - stage.px(120), width: plot.width / 2, height: stage.px(50) }}>on the bar</Label>
      <Note at={{ x: stage.cell(7, 5, 1, 1).x, y: stage.height - stage.px(80), width: stage.px(500), height: stage.px(50) }}>too low</Note>
    </Stage>
  );
};
