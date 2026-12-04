# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# parse a KiCad sexpr netlist: comps {ref:(value,footprint)}, nets {name:[(ref,pin),...]}
import re
def parse(text):
    toks=re.findall(r'\(|\)|"(?:[^"\\]|\\.)*"|[^\s()"]+',text)
    stack=[[]]
    for t in toks:
        if t=='(': stack.append([])
        elif t==')': x=stack.pop(); stack[-1].append(x)
        else: stack[-1].append(t[1:-1].replace('\\"','"') if t.startswith('"') else t)
    return stack[0][0]
def find(node,key): return [c for c in node[1:] if isinstance(c,list) and c and c[0]==key]
def val(node,key):
    f=find(node,key); return f[0][1] if f else None
def load(path):
    root=parse(open(path).read())
    comps={}
    for c in find(find(root,'components')[0],'comp'):
        comps[val(c,'ref')]=(val(c,'value'),val(c,'footprint'))
    nets={}
    for n in find(find(root,'nets')[0],'net'):
        nets[val(n,'name')]=[(val(x,'ref'),val(x,'pin')) for x in find(n,'node')]
    return comps,nets
