// Hand-written source with its timing as data (src/timings.json beside it): a box that travels
// inside a scene, to prove that <Scene> gives its children the scene's own frames and that a
// retime moves and stretches them.
import React from 'react';
import { useCurrentFrame } from 'remotion';
import { Stage, Scene, Box, Label, useStage } from '@kit';

const Mover: React.FC = () => {
  const frame = useCurrentFrame(); // the scene's own frame: 0 to 60
  const stage = useStage();
  return (
    <Box name="mover" at={{ x: stage.px(200) + stage.px(10) * frame, y: stage.px(300), width: stage.px(100), height: stage.px(100) }}>
      <Label>{Math.floor(frame)}</Label>
    </Box>
  );
};

export const Animation: React.FC = () => (
  <Stage>
    <Scene id="move">
      <Mover />
    </Scene>
  </Stage>
);
