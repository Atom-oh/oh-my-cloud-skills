import type {ComponentProps, ReactNode} from 'react';
import clsx from 'clsx';
import Link from '@docusaurus/Link';
import Translate from '@docusaurus/Translate';

export default function AnnouncementBarContent(props: ComponentProps<'div'>): ReactNode {
  return (
    <div {...props} className={clsx('release-notice', props.className)}>
      <strong>
        <Translate id="release.notice">Using co-agent 1.x?</Translate>
      </strong>{' '}
      <Link to="/docs/releases/v2.0.0">
        <Translate id="release.guide">Read the v2.0.0 migration guide</Translate>
      </Link>
    </div>
  );
}
