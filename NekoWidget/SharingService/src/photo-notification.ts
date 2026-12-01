import { ApiError } from './errors';

export function recipientLanguage(value: unknown): 'ja' | 'en' {
  if (value === undefined || value === 'ja') return 'ja';
  if (value === 'en') return 'en';
  throw new ApiError(400, 'invalid_field', 'Unsupported notification language.');
}

export function photoAlert(kind: 'new_moment' | 'heart', language?: string | null) {
  if (language === 'en') {
    return { title: 'Whisker Window', body: kind === 'new_moment' ? 'You have a new photo.' : 'Someone liked your photo.' };
  }
  return { title: 'ねこのまど', body: kind === 'new_moment' ? '新しい一枚が届きました。' : '届けた写真にハートが届きました。' };
}
