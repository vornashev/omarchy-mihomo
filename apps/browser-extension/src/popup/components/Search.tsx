import { Search as SearchIcon } from 'lucide-preact';

interface Props {
  value: string;
  placeholder: string;
  onChange: (value: string) => void;
}

export function Search({ value, placeholder, onChange }: Props) {
  return (
    <label class="search">
      <SearchIcon />
      <input
        type="search"
        placeholder={placeholder}
        aria-label={placeholder}
        value={value}
        onInput={(e) => onChange(e.currentTarget.value)}
      />
    </label>
  );
}
