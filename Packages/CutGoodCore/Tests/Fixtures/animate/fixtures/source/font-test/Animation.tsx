// The kit's font test (apps/graphics/src/kit/demo/FontTest.tsx) as agent code: one string in
// each of the brand's text-role families and in the generic fallbacks, measured on a canvas.
// An installed font measures unlike both `serif` and `sans-serif`; a missing one measures like
// `serif`. The widths become the names of kit boxes, so the worker's check report carries them.
import React, { useLayoutEffect, useState } from 'react';
import { continueRender, delayRender } from 'remotion';
import { Stage, Box, Label, useBrand, useStage, fontStack } from '@kit';

const S = 'Rag 58× 301 514 Qy@&';

export const Animation: React.FC = () => {
  const brand = useBrand();
  const stage = useStage();
  const families = [...new Set(['value', 'label', 'note', 'source'].map((r) => brand.font(r).family)), 'Avenir Next', 'NoSuchFontXYZ', 'serif', 'sans-serif'];
  const [handle] = useState(() => delayRender('measure fonts'));
  const [widths, setWidths] = useState<Record<string, number>>({});
  useLayoutEffect(() => {
    const ctx = document.createElement('canvas').getContext('2d')!;
    const out: Record<string, number> = {};
    for (const f of families) {
      ctx.font = `700 100px ${['serif', 'sans-serif'].includes(f) ? f : `'${f}'`}`;
      out[f] = Math.round(ctx.measureText(S).width * 10) / 10;
    }
    setWidths(out);
    continueRender(handle);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [handle]);
  return (
    <Stage>
      {Object.entries(widths).map(([family, width], i) => (
        <Box key={family} name={`font ${family}: ${width}`} at={stage.cell(1, 12, 1 + i, 1)}>
          <Label size={40} style={{ fontFamily: fontStack(family) }}>{`${family} ${width}`}</Label>
        </Box>
      ))}
    </Stage>
  );
};
