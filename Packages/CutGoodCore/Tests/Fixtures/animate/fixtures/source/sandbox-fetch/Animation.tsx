// Tries the network from inside the render: a name (example.com) and a bare address (1.1.1.1).
// no-cors, so that outside the sandbox the request succeeds (an opaque response, status 0)
// instead of failing on CORS, which would prove nothing.
// What happened is drawn on screen and becomes the names of two kit boxes, so the worker's
// check report says it. Inside the sandbox both must fail.
import React, { useEffect, useState } from 'react';
import { continueRender, delayRender } from 'remotion';
import { Stage, Label, useStage } from '@kit';

const attempt = (url: string) =>
  fetch(url, { cache: 'no-store', mode: 'no-cors' })
    .then((r) => `FETCHED ${r.status}`)
    .catch((e: unknown) => `BLOCKED ${String((e as Error)?.message ?? e).slice(0, 40)}`);

export const Animation: React.FC = () => {
  const stage = useStage();
  const [handle] = useState(() => delayRender('network attempt'));
  const [results, setResults] = useState<string[] | null>(null);
  useEffect(() => {
    const timeout = new Promise<string>((r) => setTimeout(() => r('BLOCKED timed out'), 8000));
    Promise.all([Promise.race([attempt('https://example.com/'), timeout]), Promise.race([attempt('https://1.1.1.1/'), timeout])]).then((r) => {
      setResults(r);
      continueRender(handle);
    });
  }, [handle]);
  return (
    <Stage>
      {(results ?? []).map((r, i) => (
        <Label key={i} name={`net ${i === 0 ? 'example.com' : '1.1.1.1'}: ${r}`} at={stage.cell(1, 12, 2 + i * 2, 2)}>
          {`${i === 0 ? 'example.com' : '1.1.1.1'}: ${r}`}
        </Label>
      ))}
    </Stage>
  );
};
