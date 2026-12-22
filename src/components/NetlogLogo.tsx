import React, { useId } from 'react';

interface NetlogLogoProps {
  className?: string;
  lightText?: boolean;
}

export function NetlogLogo({ className = "h-10 w-auto", lightText = false }: NetlogLogoProps) {
  const uid = useId();

  return (
    <span dir="ltr" className="inline-flex items-center shrink-0" style={{ direction: 'ltr', unicodeBidi: 'isolate' }}>
      <svg
        xmlns="http://w3.org"
        viewBox="0 0 380 96"
        fill="none"
        className={className}
        style={{ direction: 'ltr' }}
        role="img"
        aria-label="NETLOG Logo"
      >
        <defs>
          <linearGradient id={`grad-main-${uid}`} x1="8" y1="80" x2="112" y2="16" gradientUnits="userSpaceOnUse">
            <stop offset="0%" stopColor="#022C22" />
            <stop offset="50%" stopColor="#047857" />
            <stop offset="100%" stopColor="#10B981" />
          </linearGradient>
          <linearGradient id={`grad-dark-${uid}`} x1="16" y1="16" x2="104" y2="80" gradientUnits="userSpaceOnUse">
            <stop offset="0%" stopColor="#064E3B" />
            <stop offset="100%" stopColor="#022C22" />
          </linearGradient>
        </defs>

        <g transform="translate(8, 8)">
          <path
            d="M 14 58 C 14 74, 34 78, 48 64 L 72 36 C 86 22, 106 26, 106 42 L 106 58 C 106 74, 86 78, 72 64"
            stroke={`url(#grad-dark-${uid})`}
            strokeWidth="18"
            strokeLinecap="round"
            strokeLinejoin="round"
          />
          <path
            d="M 14 58 C 14 74, 34 78, 48 64 L 72 36 C 86 22, 106 26, 106 42 L 106 58 C 106 74, 86 78, 72 64"
            stroke="#FFFFFF"
            strokeWidth="2"
            strokeLinecap="round"
            opacity="0.85"
          />
          <path
            d="M 14 58 L 14 38 C 14 22, 34 18, 48 32 L 72 60 C 86 74, 106 70, 106 54 L 106 38"
            stroke={`url(#grad-main-${uid})`}
            strokeWidth="18"
            strokeLinecap="round"
            strokeLinejoin="round"
          />
          <path
            d="M 14 58 L 14 38 C 14 22, 34 18, 48 32 L 72 60 C 86 74, 106 70, 106 54 L 106 38"
            stroke="#FFFFFF"
            strokeWidth="2.2"
            strokeLinecap="round"
          />
        </g>

        <text
          x="138"
          y="62"
          fill={lightText ? "#FFFFFF" : "#0F172A"}
          fontFamily="'Plus Jakarta Sans', 'Inter', sans-serif"
          fontSize="42"
          fontWeight="800"
          letterSpacing="2.5"
          textAnchor="start"
          style={{ direction: 'ltr', unicodeBidi: 'bidi-override' }}
        >
          NETLOG
        </text>
      </svg>
    </span>
  );
}
